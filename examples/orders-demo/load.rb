# frozen_string_literal: true

require 'json'
require 'net/http'

module OrdersDemo
  NAMESPACE = 'OrdersDemo'
  NAMESPACE_SLUG = 'orders_demo'
  SKU = 'MUG-BLUE'
  STRING = { type: 'string' }.freeze
  QUANTITY = { type: 'integer', minimum: 1 }.freeze

  module_function

  def object(properties, required: properties.keys)
    { type: 'object', properties: properties, required: required.map(&:to_s) }
  end

  def array(items)
    { type: 'array', items: items, minItems: 1, maxItems: 1 }
  end

  def segment(tag, *fields)
    types = fields.to_h { |field| [field, field == :quantity ? QUANTITY : STRING] }
    object(types, required: []).merge(edi: { segment: tag })
  end

  def data_type(name, schema, slug)
    type = Setup::JsonDataType.find_or_initialize_by(namespace: NAMESPACE, name: name)
    type.schema = schema.deep_stringify_keys
    type.save!
    config = Setup::DataTypeConfig.find_or_initialize_by(data_type: type)
    config.update!(slug: slug) if config.new_record? || config.slug != slug
    type
  end

  def shopify
    data_type('ShopifyOrder', object({
      order_number: QUANTITY,
      line_items: array(object({ sku: STRING, quantity: QUANTITY }))
    }), 'shopify_order')
  end

  def amazon
    item = object({ product: object({ sellerSku: STRING }), quantityOrdered: QUANTITY })
    data_type('AmazonOrder', object({
      order: object({ orderId: STRING, orderItems: array(item) })
    }), 'amazon_order')
  end

  def wholesale
    schema = object({
      interchange: segment('ISA', *(1..16).map { |number| :"isa_#{number}" }),
      group: segment('GS', *(1..8).map { |number| :"gs_#{number}" }),
      transaction: segment('ST', :transaction_code, :transaction_control_number),
      beginning: segment('BEG', :purpose, :order_type, :purchase_order_number, :release, :date),
      line: segment('PO1', :line_number, :quantity, :unit, :price, :price_basis, :product_id_qualifier, :sku),
      totals: segment('CTT', :line_count),
      transaction_end: segment('SE', :segment_count, :transaction_control_number),
      group_end: segment('GE', :transaction_count, :group_control_number),
      interchange_end: segment('IEA', :group_count, :interchange_control_number)
    }).merge(edi: { virtual: true })
    data_type('WholesalePurchaseOrder', schema, 'wholesale_purchase_order')
  end

  def normalized
    data_type('Order', object({
      order_key: STRING.merge(unique: true),
      source: STRING.merge(enum: %w[shopify amazon edi]),
      source_order_id: STRING,
      sku: STRING,
      quantity: QUANTITY
    }), 'order')
  end

  def app_token(user, scope)
    name = scope == 'read' ? 'OrdersDemoReader' : 'OrdersDemoLoader'
    app = Setup::Application.find_or_create_by!(namespace: NAMESPACE, name: name)
    Cenit::OauthAccessToken.for(app.application_id, scope, user, token_span: 3600).fetch(:access_token)
  end

  def fixture(name)
    File.read(File.join(__dir__, name))
  end

  def load_json(type, file, selector, token)
    record = type.where(selector).first
    return record if record

    uri = URI("http://server:8080/api/v3/#{NAMESPACE_SLUG}/#{type.slug}")
    request = Net::HTTP::Post.new(uri)
    request['Authorization'] = "Bearer #{token}"
    request['Content-Type'] = 'application/json'
    request['Accept'] = 'application/json'
    request.body = fixture(file)
    response = Net::HTTP.start(uri.host, uri.port, open_timeout: 5, read_timeout: 20) do |http|
      http.request(request)
    end
    unless response.is_a?(Net::HTTPSuccess)
      raise "#{file}: HTTP #{response.code}: #{response.body.to_s.slice(0, 500)}"
    end

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    loop do
      return record if (record = type.where(selector).first)
      raise "#{file}: Cenit did not persist the input record" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.25
    end
  end

  def load_wholesale(type)
    selector = { 'beginning.purchase_order_number' => 'PO-2084' }
    type.where(selector).first ||
      type.create_from_edi!(fixture('wholesale-order.edi').gsub(/~\r?\n/, '~'),
                            field_separator: '*', segment_separator: '~')
  end

  def normalize(source, id, quantity, input, record, output, mapping)
    key = "#{source}:#{id}"
    name = "Normalize #{source.upcase} Order"
    id_path, sku_path, quantity_path = mapping
    code = <<~LIQUID
      {
        "order_key": "#{source}:{{ #{id_path} }}",
        "source": "#{source}",
        "source_order_id": "{{ #{id_path} }}",
        "sku": "{{ #{sku_path} }}",
        "quantity": {{ #{quantity_path} }}
      }
    LIQUID
    converter = Setup::LiquidConverter.find_or_initialize_by(namespace: NAMESPACE, name: name)
    converter.update!(source_data_type: input, target_data_type: output, code: code)
    flow = Setup::Flow.find_or_initialize_by(namespace: NAMESPACE, name: name)
    flow.update!(translator: converter, active: true)

    execution = nil
    unless (order = output.where(order_key: key).first)
      execution = flow.process(data_type: input, source_id: record.id.to_s, task_description: name, asynchronous: true)
      unless execution.is_a?(Setup::Execution)
        raise "#{name}: #{execution.try(:message) || 'no execution was created'}"
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60
      until Setup::Task::FINISHED_STATUS.include?(execution.reload.status.to_sym)
        raise "#{name}: timed out waiting for execution #{execution.id}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.25
      end
      unless execution.status.to_sym == :completed
        task = Setup::FlowExecution.where(id: execution.task_id).first
        raise "#{name}: #{execution.status}: #{task&.notifications&.desc(:created_at)&.first&.message}"
      end
      order = output.where(order_key: key).first
    end
    unless order && order['source'] == source && order['source_order_id'] == id &&
           order['sku'] == SKU && order['quantity'] == quantity
      task = Setup::FlowExecution.where(flow: flow).desc(:created_at).first
      raise "#{name}: missing or unexpected normalized order for #{key}: #{task&.notifications&.desc(:created_at)&.first&.message}"
    end
    if execution
      puts "#{name}: Completed (execution #{execution.id})"
    else
      puts "#{name}: already loaded"
    end
  end

  def load_orders(user)
    raise 'Cenit could not connect to RabbitMQ' unless Cenit::Rabbit.init

    namespace = Setup::Namespace.find_or_create_by!(name: NAMESPACE) { |record| record.slug = NAMESPACE_SLUG }
    raise "Expected namespace slug #{NAMESPACE_SLUG}, found #{namespace.slug}" unless namespace.slug == NAMESPACE_SLUG

    token = app_token(user, 'create read')
    output = normalized

    input = shopify
    record = load_json(input, 'shopify-order.json', { order_number: 1042 }, token)
    normalize('shopify', '1042', 2, input, record, output,
              %w[source.order_number source.line_items.first.sku source.line_items.first.quantity])

    input = amazon
    record = load_json(input, 'amazon-order.json', { 'order.orderId' => '111-0000100-0000143' }, token)
    normalize('amazon', '111-0000100-0000143', 3, input, record, output,
              %w[source.order.orderId source.order.orderItems.first.product.sellerSku
                 source.order.orderItems.first.quantityOrdered])

    input = wholesale
    record = load_wholesale(input)
    normalize('edi', 'PO-2084', 24, input, record, output,
              %w[source.BEG.purchase_order_number source.PO1.sku source.PO1.quantity])
  end
end

user = User.where(email: ENV.fetch('CENIT_DEMO_EMAIL', 'support@cenit.io')).first
raise 'Demo user not found. Start Cenit and set CENIT_DEMO_EMAIL to the local owner email.' unless user&.account

User.current = user
user.account.switch do
  case ARGV.fetch(0, 'load')
  when 'load' then OrdersDemo.load_orders(user)
  when 'token' then puts "CENIT_DEMO_READ_TOKEN=#{OrdersDemo.app_token(user, 'read')}"
  else raise 'Expected load or token'
  end
end
