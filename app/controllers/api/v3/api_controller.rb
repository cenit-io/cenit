require_dependency Rails.root.join('app', 'controllers', 'Oauth2AccountAuthorization.rb').to_s
require_dependency Rails.root.join('app', 'controllers', 'CorsCheck.rb').to_s

module Api::V3
  class ApiController < ApplicationController

    include ::Oauth2AccountAuthorization
    include ::CorsCheck

    before_action :allow_origin_header
    before_action :authorize_account, except: [:new_user, :cors_check]
    before_action :save_request_data, except: [:ingestion_result]
    before_action :find_model, except: [:new_user, :cors_check, :ingestion_result]
    before_action :find_item, only: [:update, :show, :destroy, :digest]
    before_action :authorize_action, except: [:new_user, :cors_check, :ingestion_result]

    rescue_from Exception, with: :exception_handler

    respond_to :json

    def index
      setup_viewport
      items = select_items
      if (distinct = params[:format]&.match(/\Adistinct\((.+)\)\Z/))
        json = klass.collection.distinct(distinct[1], items.selector)
      else
        template_options.delete(:inspecting)
        if (model_ignore = klass.index_ignore_properties).present?
          template_options[:ignore] =
            if (ignore_option = template_options[:ignore])
              unless ignore_option.is_a?(Array)
                ignore_option = ignore_option.to_s.split(',').collect(&:strip)
              end
              ignore_option + model_ignore
            else
              model_ignore
            end
        end
        maximum_entries =
          if (account = Account.current)
            account.index_max_entries
          else
            Account::DEFAULT_INDEX_MAX_ENTRIES
          end
        template_options[:max_entries] =
          if (max_entries = template_options[:max_entries])
            max_entries = max_entries.to_i
            if max_entries.zero? || max_entries > maximum_entries
              maximum_entries
            else
              max_entries
            end
          else
            maximum_entries
          end
        items_data =
          if get_limit.zero?
            []
          else
            items.map do |item|
              Template.with(item) do |template|
                template.default_hash(template_options)
              end
            end
          end
        count = items.count
        json = {
          current_page: get_page,
          count: count,
          items: items_data,
          data_type: {
            (template_options[:raw_properties] ? :_id : :id) => klass.data_type.id.to_s
          }
        }
        if get_limit.positive?
          json[:total_pages] = (count * 1.0 / get_limit).ceil
        end
      end
      render json: json
    end

    def show
      item = @item
      if (json_path = request.headers['X-JSON-Path']) && json_path =~ /\A\$(.(^[.\[\]])*(\[[0-9]+\])?)+\Z/
        json_path = json_path.split('.')
        json_path.shift
        json_path.each do |access|
          index = if (match = access.match(/(.*)\[([0-9]+)\]\Z/))
            access = match[1]
            match[2].to_i
          end
          item = item.is_a?(Array) || item.is_a?(Hash) ? item[access] : item.send(access)
          item = item[index] if index
        end
      end
      setup_viewport
      render json: to_hash(item).to_json
    end

    def new
      parser_options = self.parser_options.dup
      if klass.is_a?(Class) && klass < FieldsInspection
        parser_options[:inspect_fields] = Account.current.nil? || !::User.super_access?
      end
      if klass.is_a?(Class) && klass < Setup::AsynchronousPersistence::Model
        execution = Setup::AsynchronousPersistence.process(
          parser_options: parser_options,
          data_type_id: klass.data_type.id,
          access_scope: @oauth_scope&.to_s,
          data: request_data
        )
        render json: execution.to_hash(include_id: true, include_blanks: false), status: :accepted
      else
        parser = Parser.new(klass.data_type)
        parser_options[:create_callback] = -> model {
          fail Abort unless authorize_action(action: :create, klass: model)
        }
        parser_options[:update_callback] = -> record {
          fail Abort unless authorize_action(action: :update, item: record)
        }
        record = parser.create_from(request_data, parser_options)
        if record.errors.blank?
          extend_oauth_scope_for(record)
          if setup_viewport(:headers)
            render json: to_hash(record)
          else
            render body: nil
          end
        else
          render json: klass.pretty_errors(record), status: :unprocessable_entity
        end
      end
    rescue Abort
      # Aborted!
    end

    def update
      parser_options = self.parser_options.dup
      parser_options[:add_only] = true
      async = klass.is_a?(Class) && klass < Setup::AsynchronousPersistence::Model
      if async
        execution = Setup::AsynchronousPersistence.process(
          parser_options: parser_options,
          data_type_id: klass.data_type.id,
          record_id: @item.id,
          access_scope: @oauth_scope&.to_s,
          data: request_data,
          inspect_fields: Account.current.nil? || !::User.super_access?
        )
        render json: execution.to_hash(include_id: true, include_blanks: false), status: :accepted
      else
        @item.fill_from(request_data, parser_options)
        save_options = {}
        if @item.class.is_a?(Class) && @item.class < FieldsInspection
          save_options[:inspect_fields] = Account.current.nil? || !::User.super_access?
        end
        if Cenit::Utility.save(@item, save_options)
          if setup_viewport(:headers)
            render json: to_hash(@item)
          else
            render body: nil
          end
        else
          render json: klass.pretty_errors(@item), status: :unprocessable_entity
        end
      end
    end

    def destroy
      if @item.destroy
        render body: nil
      else
        render json: klass.pretty_errors(@item), status: :unprocessable_entity
      end
    end

    USER_MODEL_FIELDS = %w(name email password)
    USER_API_FIELDS = USER_MODEL_FIELDS + %w(token code)

    def new_user
      data = (JSON.parse(request_data) rescue {}).keep_if { |key, _| USER_API_FIELDS.include?(key) }
      data = data.with_indifferent_access
      data.reverse_merge!(email: params[:email], password: pwd = params[:password])
      data.reject! { |_, value| value.nil? }
      status = :not_acceptable
      response =
        if (token = data[:token] || params[:token])
          if (captcha_token = CaptchaToken.where(token: token).first)
            if (code = data[:code] || params[:code])
              if code == captcha_token.code
                token_data = captcha_token.data || {}
                if !data.key?(:email) || data[:email] == token_data[:email]
                  data.merge!(captcha_token.data || {}) { |_, left, right| left || right }
                  captcha_token.destroy
                  _, status, response = create_user_with(data)
                  response
                else #email mismatch
                  { email: ['does not match the one previously requested'] }
                end
              else #invalid code
                { code: ['is not valid'] }
              end
            else #code missing
              { code: ['is missing'] }
            end
          else #invalid token
            { token: ['is not valid'] }
          end
        elsif data[:email]
          data[:password] = Devise.friendly_token unless data[:password]
          if (user = User.new(data)).valid?(context: :create)
            if (captcha_token = CaptchaToken.create(email: data[:email], data: data)).errors.blank?
              status = :ok
              { token: captcha_token.token }
            else
              captcha_token.errors.to_json
            end
          else
            user.errors.to_json
          end
        else #bad request
          status = :bad_request
          { token: ['is missing'], email: ['is missing'] }
        end
      render json: response, status: status
    end

    def import_collection
      return unless authorize_action(action: :digest)
      # Package import keeps the DataType digest permission of the typed entry point.
      return unless authorize_action(action: :digest, klass: Setup::DataType)

      execution = Setup::PullImport.enqueue_payload(request, Setup::Collection)
      render json: execution.digest_receipt, status: :accepted
    rescue JSON::ParserError, ArgumentError => error
      render json: { error: error.message }, status: :bad_request
    end

    def authorize_collection_members(collection)
      authorize_action(action: :read, item: collection, klass: Setup::Collection) &&
        Setup::Collection::COLLECTING_PROPERTIES.all? do |property|
          collection.public_send(property).all? do |record|
            authorize_action(action: :read, item: record, klass: record.class)
          end
        end
    end

    def render_collection_execution(execution)
      if execution.is_a?(Setup::Execution)
        render json: execution.digest_receipt, status: :accepted
      else
        render json: { error: execution.try(:message) || 'Collection task could not be queued' },
               status: :unprocessable_entity
      end
    end

    def ingestion_result
      return unless (grant = ingestion_grant)

      ingestion = Setup::DataIngestion.where(id: params[:id], tenant_id: Account.current.id,
                                             application_id: grant.application_id.id, grant_id: grant.id).first
      return head :not_found unless ingestion && (data_type = Setup::DataType.where(id: ingestion.data_type_id).first)

      return unless ingestion_allowed?(data_type, :read)

      render json: ingestion.result
    end

    def ingest(data_type)
      return unless (grant = ingestion_grant)
      return unless ingestion_allowed?(data_type, :create)

      media_type = request.media_type
      return render(json: { error: 'unsupported_media_type' }, status: :unsupported_media_type) unless
        Setup::DataIngestion::CONTENT_TYPES.include?(media_type)
      if @request_data.bytesize > Setup::DataIngestion::MAX_BYTES
        return render json: { error: 'payload_too_large' }, status: 413
      end

      key = request.headers['Idempotency-Key'].to_s
      unless key.match?(/\A[!-~]{1,128}\z/)
        return render json: { error: 'invalid_idempotency_key' }, status: :bad_request
      end

      ingestion = Setup::DataIngestion.accept(tenant: Account.current, actor: User.current, token: @access_token,
                                              grant: grant, data_type: data_type, key: key,
                                              media_type: media_type, body: @request_data)
      response.headers['Location'] = "/api/v3/setup/data_ingestion/#{ingestion.id}/digest/result"
      render json: ingestion.result.except(:results), status: :accepted
    rescue Setup::DataIngestion::InvalidPayload => error
      render json: { error: 'invalid_payload', error_description: error.message }, status: :bad_request
    rescue Setup::DataIngestion::Conflict => error
      render json: { error: 'idempotency_conflict', error_description: error.message }, status: :conflict
    end

    def ingestion_grant
      if Setup::DataIngestion.tenant_member?(User.current, Account.current) && @access_token&.tenant_id == Account.current.id
        grant = Cenit::OauthAccessGrant.where(application_id_id: @access_token.application_id.id).first
      end
      return grant if grant

      head(@access_token ? :forbidden : :unauthorized)
      nil
    end

    def ingestion_allowed?(data_type, action)
      unless data_type.is_a?(Setup::JsonDataType)
        head :unsupported_media_type
        return false
      end

      ability_action = action == :create ? :digest : :read
      model = data_type.records_model
      if @ability.can?(ability_action, data_type) && @ability.can?(action, model) &&
         (action == :read || !User.current.read_only_in?(Account.current)) &&
         @oauth_scope.can?(ability_action, Setup::DataType) && @oauth_scope.can?(action, model)
        return true
      end

      render json: { error: 'insufficient_scope' }, status: :forbidden
      false
    end

    def digest
      request.body&.rewind
      options =
        begin
          JSON.parse(request.headers['X-Digest-Options'])
        rescue
          nil
        end
      options = {} unless options.is_a?(Hash)
      path = (params[:_digest_path] || '').split('/').map(&:presence).compact.join('_').presence
      path = path ? "digest_#{path}" : :digest
      no_logic = false
      if @item.respond_to?(method = "#{request.method.to_s.downcase}_#{path}") || @item.respond_to?(method = path)
        render @item.send(method, request, options)
      elsif @item.respond_to?(method = "handle_#{request.method.to_s.downcase}_#{path}")
        @item.send(method, self)
      elsif @item.is_a?(Setup::CenitDataType)
        model = @item.build_in.model
        if model.respond_to?(method = "#{request.method.to_s.downcase}_#{path}") || model.respond_to?(method = path)
          render model.send(method, request, options)
        elsif model.respond_to?(method = "handle_#{request.method.to_s.downcase}_#{path}")
          @item.send(method, self)
        else
          no_logic = true
        end
      else
        no_logic = true
      end
      if no_logic
        render json: {
          error: "No processable logic defined by #{@item.orm_model.data_type.custom_title}"
        }, status: :not_acceptable
      end
    end

    attr_reader :model, :access_token

    def setup_request(options = {})
      if (@klass = options[:klass])
        @ns_name = @klass.data_type.namespace
      else
        @ns_name = nil
      end
      @ns_slug = options[:namespace] || params[:__ns_]
      @model = options[:model] || params[:__model_]
      @_id = options[:id] || params[:__id_]
      @format = options[:format] || params[:format]
      @path = options[:path] || "#{params[:path]}.#{params[:format]}" if params[:path] && params[:format]
      query_selector(options[:selector])
    end

    def find_item
      if (id = @_id) == 'me' && klass == User
        id = User.current_id
      elsif id == 'current' && klass == Account
        id = Account.current_id
      end
      if (@item = accessible_records.where(id: id).first)
        @item
      else
        render json: { status: 'item not found' }, status: :not_found
        false
      end
    end

    PARSER_OPTIONS = %w(add_only primary_field ignore reset update skip_refs_binding add_new).collect(&:to_sym)

    def parser_options
      @parser_options ||=
        begin
          unless (opts = Cenit::Utility.json_value_of(request.headers['X-Parser-Options'])).is_a?(Hash)
            opts = {}
          end
          PARSER_OPTIONS.each do |opt|
            next unless params.key?(opt)
            opts[opt] = Cenit::Utility.json_value_of(params[opt])
          end
          %w(primary_field primary_fields ignore reset update).each do |option|
            unless (value = opts.delete(option)).is_a?(Array)
              value = value.to_s.split(',').collect(&:strip)
            end
            opts[option] = value
          end
          opts
        end
    end

    def template_options
      @template_options ||=
        begin
          unless (opts = Cenit::Utility.json_value_of(request.headers['X-Template-Options'])).is_a?(Hash)
            opts = {}
          end
          opts = opts.with_indifferent_access
          if query_selector.present? && klass
            %w(only ignore embedding).each do |option|
              if query_selector.key?(option) && !klass.property?(option)
                unless (value = query_selector.delete(option)).is_a?(Array)
                  value = value.to_s.split(',').collect(&:strip)
                end
                opts[option] = value
              end
            end
          end
          if (fields_option = query_selector.delete(:fields)) || !opts.key?(:only)
            fields_option =
              case fields_option
                when Array
                  fields_option
                when Hash
                  fields_option.collect { |field, presence| presence.to_b ? field : nil }.select(&:presence)
                else
                  fields_option.to_s.split(',').collect(&:strip)
              end
            opts[:only] = fields_option
          end
          opts
        end
    end

    def setup_viewport(source = nil)
      unless source == :headers || template_options.key?(:viewport) || request_data.blank?
        template_options[:viewport] = request_data
      end
      unless template_options[:viewport] || template_options.key?(:include_id)
        template_options[:include_id] = true
      end
      template_options.key?(:viewport)
    end

    def query_options
      @query_options ||=
        if (opts = Cenit::Utility.json_value_of(request.headers['X-Query-Options'])).is_a?(Hash)
          opts
        else
          {}
        end.with_indifferent_access
    end

    def query_selector(selector = nil)
      parse_query_params =
        if selector
          @criteria = nil
        else
          selector = request.headers['X-Query-Selector']
          true
        end
      @criteria ||=
        begin
          unless (selector = Cenit::Utility.json_value_of(selector)).is_a?(Hash)
            selector = {}
          end
          selector = selector.with_indifferent_access
          if parse_query_params
            selector.merge!(
              params.permit!.reject do |key, _|
                %w(controller action __ns_ __model_ __id_ format api _digest_path).include?(key)
              end
            )
          end
          %w(page limit).each do |key|
            next unless selector.key?(key) && klass && !klass.property?(key)
            query_options[key] = selector.delete(key)
          end
          selector
        end
    end

    def create_user_with(data)
      status = :not_acceptable
      data[:password] ||= Devise.friendly_token
      data.reject! { |key, _| USER_MODEL_FIELDS.exclude?(key) }
      current_account = Account.current
      begin
        Account.current = nil
        (user = ::User.new(data)).save
      rescue
        user #TODO Handle sending confirmation email error
      ensure
        Account.current = current_account
      end
      response =
        if user.errors.blank?
          status = :ok
          { id: user.id.to_s, number: user.number, token: user.authentication_token }
        else
          user.errors.to_json
        end
      [user, status, response]
    end

    def get_limit
      @limit ||=
        begin
          limit_option = query_options.delete(:limit)
          limit = (query_selector.delete(:limit) || limit_option || Kaminari.config.default_per_page).to_i
          if limit.negative?
            Kaminari.config.default_per_page
          else
            [Kaminari.config.default_per_page, limit].min
          end
        end
    end

    def get_page
      @page ||=
        if (page = query_options.delete(:page))
          page.to_i
        else
          1
        end
    end

    def select_items
      asc = true
      if (order = query_selector.delete(:order))
        order.strip!
        asc = !order.match(/^-.*/)
      end

      limit = get_limit
      page = get_page
      skip = page < 1 ? 0 : (page - 1) * limit

      items = accessible_records.limit(limit).skip(skip).and(query_selector)

      if (sort = query_options[:sort])
        sort.each do |field, sort_option|
          items =
            case sort_option
              when 1
                items.asc(field)
              when -1
                items.desc(field)
              else
                items
            end
        end
      end
      if order
        if asc
          items.ascending(*order.split(','))
        else
          items.descending(*order.slice(1..-1).split(','))
        end
      else
        items
      end
    end

    def to_hash(item)
      Template.with(item) { |template| template.to_hash(template_options) }
    end

    def authorize_action(options = {})
      action = options[:action] || @_action_name
      success = true
      if klass
        action_symbol =
          case action
            when 'index', 'show'
              :read
            when 'new', 'import_collection'
              :create
            when 'destroy'
              :delete
            else
              action.to_sym
          end
        target_model = options[:klass] || klass
        target = options[:item] || target_model || @item || klass
        ability_allowed = @ability.can?(action_symbol, target) &&
          (!@ability.user&.read_only_in?(Account.current) || read_only_action?(action_symbol))
        oauth_allowed = @oauth_scope.nil? || @oauth_scope.can?(action_symbol, target_model)
        if ability_allowed && oauth_allowed
          @access_token.hit if @access_token
        else
          success = false
          unless options[:skip_response]
            if !ability_allowed
              error_description = 'The requested action is not permitted for the current user or session'
              render json: {
                error: 'forbidden',
                error_description: error_description,
                access_scope: @oauth_scope&.to_s,
                requested_action: action_symbol,
                requested_model: target_model&.to_s,
                authorization_context: @access_token ? 'oauth_ability_denied' : 'session_ability_denied'
              }, status: :forbidden
            else
              error_description = 'The requested action is out of the access token scope'
              response.headers['WWW-Authenticate'] = %(Bearer realm="example",error="insufficient_scope",error_description=#{error_description})
              render json: {
                error: 'insufficient_scope',
                error_description: error_description,
                access_scope: @oauth_scope&.to_s,
                requested_action: action_symbol,
                requested_model: target_model&.to_s,
                authorization_context: 'oauth_scope_denied'
              }, status: :forbidden
            end
          end
        end
      else
        success = false
        unless options[:skip_response]
          if Account.current
            render json: { error: 'no model found' }, status: :not_found
          else
            error_description = 'The requested action is out of the access token scope'
            response.headers['WWW-Authenticate'] = %(Bearer realm="example",error="insufficient_scope",error_description=#{error_description})
            render json: {
              error: 'insufficient_scope',
              error_description: error_description,
              access_scope: @oauth_scope&.to_s,
              requested_action: action_symbol
            }, status: :forbidden
          end
        end
      end
      success
    end

    protected

    def process_action(*args)
      # Ingestion parses a bounded raw body and keeps it out of Rails parameter logs.
      request.request_parameters = {} if ingestion_request?
      super
    end

    def ingestion_request?
      request.post? && request.path_parameters[:_digest_path].to_s.split('/').reject(&:blank?) == ['ingest']
    end

    def read_only_action?(action)
      return true if action == :read

      # Digest routes include commands that mutate state even on GET.
      return false unless action == :digest && request.get? && @item.is_a?(Setup::DataType)

      ['', 'schema', 'config', 'search', 'origins', 'download'].include?(params[:_digest_path].to_s)
    end

    def authorized_action?
      authorize_action(skip_response: true)
    end

    def exception_handler(exception)
      responder = Cenit::Responder.new(@request_id, exception)
      render json: responder, root: false, status: responder.code
      false
    end

    def find_model
      if klass
        true
      else
        render json: { status: 'model not found' }, status: :not_found
        false
      end
    end

    def get_data_type_by_slug(slug)
      if slug
        @data_types[slug] ||=
          begin
            build_in = nil
            if @ns_slug == 'setup' || @ns_slug == 'cenit'
              build_in_name =
                if slug == 'trace'
                  Mongoid::Tracer::Trace.to_s
                else
                  "#{@ns_slug.camelize}::#{slug.camelize}"
                end
              build_in =
                Setup::BuildInDataType[build_in_name] ||
                  Setup::BuildInDataType[slug.camelize] ||
                  Setup::BuildInFileType[build_in_name]
            end
            build_in ||
              begin
                if @ns_name.nil?
                  ns = Setup::Namespace.where(slug: @ns_slug).first
                  @ns_name = ns&.name || ''
                end
                if @ns_name
                  Setup::DataType.where(namespace: @ns_name, slug: slug).first ||
                    Setup::DataType.where(namespace: @ns_name, slug: slug.singularize).first ||
                    Setup::DataType.where(namespace: @ns_name.camelize, name: slug.camelize).first
                else
                  nil
                end
              end
          end
      else
        nil
      end
    end

    def get_data_type(root)
      get_data_type_by_slug(root) if root
    end

    def get_model(root)
      if (data_type = get_data_type(root))
        data_type.records_model
      else
        nil
      end
    end

    def klass
      @klass ||= get_model(model)
    end

    def accessible_records
      (@ability && klass.accessible_by(@ability, :read)) || klass.all
    end

    def save_request_data
      @data_types ||= {}
      @request_id = request.uuid
      @request_data =
        if ingestion_request?
          max_bytes = Setup::DataIngestion::MAX_BYTES
          if request.content_length.to_i > max_bytes
            head 413
            return
          end
          request.body&.read(max_bytes + 1).to_s
        else
          request.body&.read.to_s
        end
      setup_request
    end

    def extend_oauth_scope_for(record)
      return unless @access_token && record.is_a?(Setup::DataType)
      access_grant = @access_token.access_grant
      return unless access_grant

      criterion = { '_id' => { '$in' => [record.id.to_s] } }
      scope = Cenit::OauthScope.new(access_grant.scope)
      extended_scope = scope.merge("create read update delete digest #{criterion.to_json}")
      if extended_scope.to_s != access_grant.scope.to_s
        access_grant.scope = extended_scope.to_s
        access_grant.save
        @oauth_scope = access_grant.oauth_scope
      end
    rescue => ex
      Setup::SystemReport.create(message: "Failed to extend OAuth scope for #{record.try(:custom_title) || record.class}: #{ex.message}", type: :warning)
    end

    private

    attr_reader :request_data

    class Parser
      include Setup::DataTypeParser

      def initialize(data_type)
        @data_type = data_type
      end

      def parser_data_type
        @data_type
      end

      def method_missing(symbol, *args, &block)
        parser_data_type.send(symbol, *args, &block)
      end
    end

    class Template
      class << self
        include Edi::Formatter

        def with(record)
          Thread.current[SELF_RECORD_KEY] = record
          yield self
        ensure
          Thread.current[SELF_RECORD_KEY] = nil
        end

        def self_record
          Thread.current[SELF_RECORD_KEY]
        end

      end

      SELF_RECORD_KEY = "[cenit]#{self}.self_record"
    end

    class Abort < Exception; end
  end
end

module Cenit
  App.module_eval do

    def post_digest_config(request, _options = {})
      self.configuration = request.body.read
      if save
        {
          body: nil
        }
      else
        {
          json: self.class.pretty_errors(self),
          status: :unprocessable_entity
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  BuildInApp.module_eval do

    def get_digest_reinstall(_request, _options = {})
      if User.current_super_admin?
        execution = ::Setup::BuildInAppReinstall.process(
          build_in_app_id: id,
          task_description: "Re-installing build-in app #{app_module_name}"
        )
        if execution.is_a?(Setup::SystemNotification)
          fail execution.message
        end
        {
          json: execution.to_hash(include_id: true, include_blanks: false)
        }
      else
        {
          json: { '$': 'Not authorized' },
          status: :unauthorized
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  ApplicationId.class_eval do

    def get_digest_switch_trust(_request, options = {})
      self.trusted = !trusted
      if save
        {
          json: to_hash(options)
        }
      else
        {
          json: self.class.pretty_errors(self),
          status: :unprocessable_entity
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  ActiveTenant.class_eval do
    class << self

      def get_digest_clean(_request, _options = {})
        clean_all
        {
          body: nil
        }
      rescue
        {
          json: { '$': [$!.message] },
          status: :unprocessable_entity
        }
      end

      def get_digest_list(_request, _options = {})
        hash = to_hash
        active_tenants = ::Account.where(:id.in => hash.keys).to_a.map do |tenant|
          {
            tenant: {
              _reference: true,
              id: tenant.id.to_s,
              name: tenant.name
            },
            tasks: hash[tenant.id.to_s]
          }
        end
        {
          json: active_tenants
        }
      rescue
        {
          json: { '$': [$!.message] },
          status: :unprocessable_entity
        }
      end
    end
  end

  OauthAccessGrant.class_eval do

    def handle_get_digest_tokens(controller)
      return unless controller.authorize_action(action: :read, item: self, klass: self.class)

      controller.render json: tokens.map { |token|
        { id: token.id.to_s, expires_at: token.expires_at, note: token.data&.fetch('note', nil),
          current: token.id == controller.access_token&.id }
      }
    end

    def handle_post_digest_token(controller)
      return unless controller.authorize_action(action: :update, item: self, klass: self.class)

      body = controller.request.raw_post
      data = body.blank? ? {} : JSON.parse(body)
      raise ArgumentError unless data.is_a?(Hash)

      lifetime = data.fetch('token_span', 30.days.to_i)
      note = data.fetch('note', '')
      unless lifetime.is_a?(Integer) && lifetime.between?(1, 365.days.to_i) && note.is_a?(String) && note.length <= 255
        return controller.render json: { error: 'invalid_token_options' }, status: :unprocessable_entity
      end

      if data.key?('rotates_id')
        old_token = tokens.where(id: data['rotates_id'].to_s).first
        return controller.head :not_found unless old_token
        return controller.head :conflict if old_token.id == controller.access_token&.id
      end

      token = OauthAccessToken.create!(tenant: Account.current, application_id: application_id,
                                       user: ::User.current, token_span: lifetime, data: { 'note' => note })
      if old_token && tokens.where(id: old_token.id).delete_all != 1
        token.destroy
        return controller.head :conflict
      end
      controller.response.headers['Cache-Control'] = 'no-store'
      controller.render json: { id: token.id.to_s, access_token: token.token, token_type: 'Bearer',
                                expires_at: token.expires_at, expires_in: lifetime }, status: :created
    rescue JSON::ParserError, ArgumentError
      controller.render json: { error: 'invalid_token_options' }, status: :bad_request
    end

    def handle_delete_digest_token(controller)
      return unless controller.authorize_action(action: :update, item: self, klass: self.class)

      token = tokens.where(id: controller.request.query_parameters['id'].to_s).first
      return controller.head :not_found unless token
      return controller.head :conflict if token.id == controller.access_token&.id

      if token.destroy
        controller.head :no_content
      else
        controller.render json: OauthAccessToken.pretty_errors(token), status: :unprocessable_entity
      end
    end
  end
end

module Setup
  DataType.class_eval do

    def handle_post_digest_ingest(controller)
      controller.ingest(self)
    end

    def handle_get_digest(controller)
      if (id = controller.request.headers['X-Record-Id'])
        controller.setup_request(namespace: ns_slug, klass: records_model, id: id)
        controller.show if (item = controller.find_item) && controller.authorize_action(
          action: :read,
          item: item,
          klass: records_model
        )
      else
        controller.setup_request(namespace: ns_slug, klass: records_model)
        controller.index if controller.authorize_action(
          action: :read,
          klass: records_model
        )
      end
    end

    def handle_get_digest_search(controller)
      request_selector = controller.query_selector
      query = request_selector.delete('query')
      search_selector = records_model.search_selector(query)
      unless request_selector.empty?
        search_selector = { '$and' => [request_selector, search_selector] }
      end
      controller.setup_request(
        namespace: ns_slug,
        klass: records_model,
        selector: search_selector
      )
      controller.index if controller.authorize_action(
        action: :read,
        klass: records_model
      )
    end

    def handle_post_digest(controller)
      controller.setup_request(namespace: ns_slug, klass: records_model)
      controller.new
    end

    def handle_delete_digest(controller)
      query = where(controller.query_selector)
      response =
        if query.count == 1
          item = query.first
          if controller.authorize_action(action: :delete, item: item, klass: records_model)
            if item.destroy
              { body: nil }
            else
              {
                json: records_model.pretty_errors(item),
                status: :unprocessable_entity
              }
            end
          end
        elsif controller.authorize_action(action: :delete, klass: records_model)
          execution = Deletion.process(
            data_type_id: id,
            selector: controller.query_selector.to_json,
            task_description: "Deleting #{name.to_title.pluralize}"
          )
          {
            json: controller.to_hash(execution),
            status: :accepted
          }
        end
      controller.render response if response
    end

    def digest_schema(request, options = {})
      data =
        if request.get?
          merged_schema(options)
        else
          merge_schema(JSON.parse(request.body.read), options)
        end
      {
        json: data
      }
    rescue Exception => ex
      {
        json: { error: ex.message },
        status: :bad_request
      }
    end

    def get_digest_origins(_request, _options = {})
      model = records_model
      origins =
        if (model.is_a?(Class) && model < CrossOrigin::Document) || model == Collection
          origins = model.origins
                      .map(&:to_sym)
                      .select { |origin| Crossing.authorized_crossing_origins.include?(origin) }
                      .map { |a| [a, a] }.to_h
          unless User.current_cross_shared?
            origins.delete(:shared)
          end
          origins.keys
        else
          [:default]
        end
      {
        body: origins.map(&:to_s)
      }
    rescue
      {
        json: { error: $!.message },
        status: :bad_request
      }
    end

    def post_digest_cross(request, _options = {})
      fail 'Unable to cross' unless model.is_a?(Class) && (
        model < CrossOrigin::Document ||
        model == Collection
      )
      if model == Setup::CrossSharedCollection && !User.super_access?
        return { json: { error: 'forbidden' }, status: :forbidden }
      end
      options = JSON.parse(request.body.read)
      execution = Setup::Crossing.process(
        data_type_id: id,
        selector: options['selector'].to_json,
        origin: options['origin'],
        task_description: "Crossing #{name.to_title.pluralize}"
        #TODO Cross dependencies option
        )
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end

    def post_digest_pull_import(request, options = {})
      execution = Setup::PullImport.enqueue_payload(request, records_model, options)
      { json: execution.digest_receipt, status: :accepted }
    rescue JSON::ParserError, ArgumentError => error
      { json: { error: error.message }, status: :bad_request }
    end

  end

  [FileDataType, JsonDataType].each do |k|
    k.class_eval do

      def get_digest_config(_request, _options = {})
        if (config = self.config).new_record?
          config = {}
        else
          config = config.to_hash
        end
        {
          json: config
        }
      rescue
        {
          json: { '$': [$!.message] },
          status: :unprocessable_entity
        }
      end

      def post_digest_config(request, _options = {})
        hash = JSON.parse(request.body.read)
        config.slug = hash['slug']
        config.trace_on_default = hash['trace_on_default']
        config.save!
        {
          json: config.to_hash(include_id: true)
        }
      rescue
        {
          json: { '$': [$!.message] },
          status: :unprocessable_entity
        }
      end
    end
  end

  PullImport.class_eval do
    def post_digest_pull(_request, _options = {})
      execution = self.retry
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.digest_receipt,
        status: :accepted
      }
    rescue
      {
        json: { error: $!.message },
        status: :bad_request
      }
    end
  end

  FileDataType.class_eval do

    def handle_post_digest_upload(controller)
      request = controller.request
      options = Cenit::Utility.json_value_of(request.headers['X-Digest-Options'])
      options = options.is_a?(Hash) ? options.slice('id', 'filename', 'contentType', 'add_new') : {}
      file = where(id: options['id']).first if options['id'] && !options['add_new']
      if file
        return unless controller.authorize_action(action: :update, item: file, klass: records_model)
      else
        return unless controller.authorize_action(action: :create, klass: records_model)
        options['add_new'] = true
      end

      if request.media_type == 'multipart/form-data'
        readable = request.params[:data] || request.params[:file]
        unless readable.is_a?(ActionDispatch::Http::UploadedFile)
          return controller.render json: { error: 'missing_file' }, status: :bad_request
        end
        options['filename'] ||= readable.original_filename
        options['contentType'] ||= readable.content_type
      else
        readable = request.body
        options['contentType'] ||= request.media_type
      end
      readable.rewind
      file = create_from(readable, options.with_indifferent_access)
      if file.errors.present?
        controller.render json: records_model.pretty_errors(file), status: :unprocessable_entity
      else
        controller.render json: { id: file.id.to_s, filename: file.filename, contentType: file.contentType,
                                  length: file.length, md5: file.md5, public_url: file.try(:public_url) }, status: :ok
      end
    rescue ArgumentError, TypeError
      controller.render json: { error: 'invalid_file' }, status: :bad_request
    end

    def handle_get_digest_download(controller)
      id = controller.query_selector[:id]
      unless id.is_a?(String) && id.present?
        return controller.render json: { error: 'file_id_required' }, status: :bad_request
      end
      return controller.head :not_found unless (file = where(id: id).first)
      return unless controller.authorize_action(action: :read, item: file, klass: records_model)

      controller.send_data(file.data, filename: file.filename, type: file.contentType, disposition: 'attachment')
    end
  end

  Flow.class_eval do

    def post_digest(request, _options = {})
      begin
        message = JSON.parse(request.body.read)
        fail unless message.is_a?(Hash)
      rescue
        message = {}
      end
      if (selector = message['selector'])
        message['selector'] = selector.to_json
      end
      begin
        execution = process(message.with_indifferent_access)
        if execution.is_a?(Setup::SystemNotification)
          fail execution.message
        end
        execution.reload
        {
          json: execution.digest_receipt.merge(
            _id: execution.id.to_s,
            task_id: execution.task_id&.to_s,
            started_at: execution.started_at,
            completed_at: execution.completed_at,
            created_at: execution.created_at,
            updated_at: execution.updated_at
          ).compact
        }
      rescue
        {
          json: { error: $!.message },
          status: :bad_request
        }
      end
    end
  end

  Algorithm.class_eval do

    def post_digest(request, _options = {})
      hash = input = JSON.parse(request.body.read)
      if input.is_a?(Array)
        hash = parameters.map { |p, index| [p.name, input[index]] }
      else
        input = parameters.map { |p| hash[p.name] }
      end
      Mongoff::Validator.validate_instance(
        hash,
        schema: configuration_schema,
        data_type: self.class.data_type
      )
      execution = run_asynchronous(input)
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      execution.reload
      { json: execution.digest_receipt }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  Template.class_eval do

    def post_digest(request, _options = {})
      options = JSON.parse(request.body.read)
      execution = Setup::Translation.process(
        translator_id: id,
        data_type_id: (
          options['source_data_type_id'] ||
            options['data_type_id'] ||
              ((data_type = options['data_type']) && data_type['id']) ||
                source_data_type_id
        ),
        selector: options['selector'].to_json,
        skip_notification_level: true,
        #options: @form_object.options TODO Template options
      )
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  ParserTransformation.class_eval do

    def post_digest(request, options = {})
      readable =
        if request.content_type.downcase == 'multipart/form-data'
          request.params[:data] || request.params[:file] || fail('Missing data (or file) part')
        else
          request.body
        end
      readable.rewind
      msg = {
        translator_id: id,
        data_type_id: (
          options['target_data_type_id'] ||
            options['data_type_id'] ||
              ((data_type = options['data_type']) && data_type['id']) ||
                target_data_type_id
        ),
        #decompress_content: decompress, TODO Parser options
        data: BSON::Binary.new(readable.read),
        #options: @form_object.options
      }
      execution = Setup::DataImport.process(msg)
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  UpdaterTransformation.class_eval do

    def post_digest(request, _options = {})
      options = JSON.parse(request.body.read)
      execution = Setup::Translation.process(
        translator_id: id,
        data_type_id: (
          options['target_data_type_id'] ||
            options['data_type_id'] ||
              ((data_type = options['data_type']) && data_type['id']) ||
                target_data_type_id
        ),
        selector: options['selector'].to_json,
        skip_notification_level: true,
        #options: @form_object.options TODO Updater options
        )
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  ConverterTransformation.class_eval do

    def post_digest(request, _options = {})
      options = JSON.parse(request.body.read)
      execution = Setup::Translation.process(
        translator_id: id,
        data_type_id: (
        options['target_data_type_id'] ||
          options['data_type_id'] ||
          ((data_type = options['data_type']) && data_type['id']) ||
          target_data_type_id
        ),
        selector: options['selector'].to_json,
        skip_notification_level: true,
      #options: @form_object.options TODO Convert options
        )
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  Collection.class_eval do

    def handle_get_digest_export(controller)
      return unless controller.authorize_collection_members(self)
      controller.render json: collecting_data.merge(name: name, title: title, readme: readme)
    end

    def handle_post_digest_share(controller)
      return unless controller.authorize_action(action: :update, item: self) &&
                    controller.authorize_collection_members(self)

      data = JSON.parse(controller.request.raw_post)
      unless data.is_a?(Hash) && %w(name summary).all? { |key| data[key].is_a?(String) && data[key].present? }
        raise ArgumentError, 'A package name and summary are required'
      end
      metadata = data.slice('name', 'title', 'summary', 'readme', 'shared_version', 'pull_parameters', 'dependencies')
      controller.render_collection_execution(CollectionSharing.process(collection_id: id, data: metadata.to_json))
    rescue JSON::ParserError, ArgumentError => error
      controller.render json: { error: error.message }, status: :bad_request
    end

    def handle_post_digest_push(controller)
      return unless controller.authorize_action(action: :update, item: self) &&
                    controller.authorize_collection_members(self)

      data = JSON.parse(controller.request.raw_post)
      if data.is_a?(Hash)
        reference = data['shared_collection']
        package_id = data['shared_collection_id'] || (reference['id'] if reference.is_a?(Hash))
      end
      package = CrossSharedCollection.where(id: package_id).first if package_id.is_a?(String)
      unless package
        return controller.render json: { status: 'item not found' }, status: :not_found
      end
      return unless controller.authorize_action(action: :read, item: package, klass: CrossSharedCollection) &&
                    controller.authorize_action(action: :update, item: package, klass: CrossSharedCollection)

      controller.render_collection_execution(Push.process(source_collection_id: id, shared_collection_id: package.id))
    rescue JSON::ParserError, ArgumentError => error
      controller.render json: { error: error.message }, status: :bad_request
    end

    def delete_digest_shred(_request, _options = {})
      execution = Setup::CollectionShredding.process(
        collection_id: id,
        task_description: "Shredding collection #{name}"
      )
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end

  end

  CrossSharedCollection.class_eval do
    def handle_post_digest_pull(controller)
      return unless controller.authorize_action(action: :read, item: self) &&
                    controller.authorize_action(action: :create, klass: Collection)

      data = JSON.parse(controller.request.raw_post)
      raise ArgumentError, 'Expected an object with pull parameters' unless data.is_a?(Hash)
      parameters = data.fetch('pull_parameters', {})
      raise ArgumentError, 'Pull parameters must be an object' unless parameters.is_a?(Hash)
      each_pull_parameter do |parameter|
        if parameter.required? && [nil, '', []].include?(parameters[parameter.id.to_s])
          raise ArgumentError, "Missing required parameter: #{parameter.label}"
        end
      end
      controller.render_collection_execution(pull(pull_parameters: parameters))
    rescue JSON::ParserError, ArgumentError => error
      controller.render json: { error: error.message }, status: :bad_request
    end

    def handle_post_digest_reinstall(controller)
      return unless controller.authorize_action(action: :update, item: self)

      controller.render_collection_execution(SharedCollectionReinstall.process(shared_collection_id: id))
    end
  end

  SharedCollectionPull.class_eval do
    def handle_post_digest_pull(controller)
      return unless controller.authorize_action(action: :read, item: self) &&
                    controller.authorize_action(action: :create, klass: Collection)

      unless status == :paused && pull_request.present? && pulled_request.blank?
        return controller.render json: { error: 'No pending pull review' }, status: :conflict
      end
      controller.render_collection_execution(self.retry)
    end
  end

  Task.class_eval do

    def post_digest_retry(_request, _options = {})
      if (execution = retry_from_api)
        { json: execution.digest_receipt, status: :accepted }
      else
        { json: { error: 'task_not_retryable' }, status: :conflict }
      end
    end

    def post_digest_schedule(request, _options = {})
      sch_data = request.body.read.strip
      sch_data = sch_data.empty? ? {} : JSON.parse(sch_data)
      scheduler =
        if sch_data.empty?
          nil
        else
          Setup::Scheduler.create_from_json!(sch_data)
        end
      execution = schedule(scheduler, :exception)
      unless execution
        fail "Can't #{scheduler ? 're-' : 'un'}schedule right now, the task is #{status}"
      end
      if execution.is_a?(Setup::SystemNotification)
        fail execution.message
      end
      {
        json: execution.to_hash(include_id: true, include_blanks: false),
        status: :accepted
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  Application.class_eval do

    def get_digest_access(_request, options = {})
      access_grant = ::Cenit::OauthAccessGrant.where(
        application_id_id: application_id_id
      ).first
      if access_grant
        {
          json: access_grant.to_hash(options)
        }
      else
        {
          body: nil,
          status: :not_found
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end

    def post_digest_access(request, options = {})
      scope = ::Cenit::OauthScope.new(JSON.parse(request.body.read)['scope'])
      fail 'Is not valid' unless scope.valid?
      access_grant = ::Cenit::OauthAccessGrant.where(
        application_id_id: application_id_id
      ).first
      if access_grant
        access_grant.scope = scope.to_s
      else
        access_grant = ::Cenit::OauthAccessGrant.new(
          application_id_id: application_id_id,
          scope: scope.to_s
        )
      end
      access_grant.save!
      {
        json: access_grant.to_hash(options)
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end

    def get_digest_registration(_request, _options = {})
      {
        json: {
          slug: application_id.slug.presence,
          oauth_name: application_id.oauth_name.presence
        }
      }
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end

    def post_digest_registration(request, options = {})
      data = JSON.parse(request.body.read).with_indifferent_access
      app_id = application_id
      if app_id.regist_with(data).valid? && app_id.save
        {
          json: app_id.to_hash(options)
        }
      else
        {
          json: ::Cenit::ApplicationId.pretty_errors(app_id),
          status: :unprocessable_entity
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end

  EmailNotification.class_eval do

    def self.get_digest_email_data_type(_request, _options = {})
      if (data_type = Setup::Configuration.singleton_record.email_data_type)
        {
          json: {
            id: data_type.id.to_s,
            namespace: data_type.namespace,
            name: data_type.name
          }
        }
      else
        {
          body: nil
        }
      end
    rescue
      {
        json: { '$': [$!.message] },
        status: :unprocessable_entity
      }
    end
  end
end

require 'mongoff/grid_fs/file'

module Mongoff
  module GridFs
    File.class_eval do

      def post_digest(request, options = {})
        fill_from(options)
        self.data = request.body
        save
        {
          json: Api::V3::ApiController::Template.with(self) { |template| template.to_hash }
        }
      rescue Exception => ex
        {
          json: { error: ex.message },
          status: :bad_request
        }
      end

      def handle_get_digest(controller)
        controller.send_data(data, filename: filename, type: contentType)
      end
    end
  end
end

{
  get: {
    cancel: Cancelable,
    switch: Switchable
  }
}.each do |method, actions|
  actions.each do |action, mod|
    mod.module_eval <<-RUBY
      def #{method}_digest_#{action}(_request, options = {})
        #{action}
        {
          json: to_hash(options)
        }
      rescue
        {
          json: { error: $!.message },
          status: :bad_request
        }
      end
    
      ClassMethods.module_eval do
        def #{method}_digest_#{action}(_request, options = {})
          #{action}_all(where(options['selector'] || {}))
          {
            body: nil
          }
        rescue
          {
            json: { error: $!.message },
            status: :bad_request
          }
        end
      end
    RUBY
  end
end

::Account.class_eval do

  def delete_digest_shred(_request, _options = {})
    clean_up
    {
      body: nil
    }
  rescue
    {
      json: { '$': [$!.message] },
      status: :unprocessable_entity
    }
  end
end

::User.class_eval do
  def get_digest_switch_sudo(_request, options = {})
    if has_role?(:super_admin)
      if update(super_admin_enabled: !super_admin_enabled)
        {
          json: to_hash(options)
        }
      else
        {
          json: self.class.pretty_errors(self),
          status: :unprocessable_entity
        }
      end
    else
      {
        json: { '$': 'Not super user' },
        status: :unauthorized
      }
    end
  rescue
    {
      json: { '$': [$!.message] },
      status: :unprocessable_entity
    }
  end
end
