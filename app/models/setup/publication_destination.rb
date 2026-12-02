require 'uri'

module Setup
  class PublicationDestination
    include CenitScoped
    include NamespaceNamed

    METHODS = %w[PATCH POST PUT].freeze
    RESERVED_HEADERS = %w[host content-length transfer-encoding connection upgrade].freeze
    RESERVED_IDEMPOTENCY_HEADERS = (RESERVED_HEADERS + %w[authorization proxy-authorization cookie content-type accept]).freeze
    build_in_data_type.referenced_by(:namespace, :name).and(properties: { write_method: { enum: METHODS } })

    field :write_url, type: String
    field :read_url, type: String
    field :write_method, type: String, default: 'PUT'
    field :write_template, type: String
    field :read_template, type: String
    field :idempotency_header, type: String

    attr_readonly :write_url, :read_url, :write_method, :idempotency_header

    validates_inclusion_of :write_method, in: METHODS
    validates_length_of :write_template, :read_template, maximum: 16_384, allow_blank: true
    validates_format_of :idempotency_header, with: /\A[A-Za-z][A-Za-z0-9-]{0,63}\z/, allow_blank: true
    validate :validate_endpoints

    def endpoint(value)
      return if value.blank? || value.bytesize > 2_048

      uri = URI.parse(value).normalize
      uri if uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.fragment.nil?
    rescue URI::InvalidURIError
      nil
    end

    def address
      endpoint(write_url).to_s
    end

    private

    def validate_endpoints
      write = endpoint(write_url)
      read = endpoint(read_url)
      errors.add(:write_url, 'must be an HTTPS endpoint') unless write
      errors.add(:read_url, 'must be an HTTPS endpoint on the write origin') unless
        read && write && [read.host, read.port] == [write.host, write.port]
      if RESERVED_IDEMPOTENCY_HEADERS.include?(idempotency_header.to_s.downcase)
        errors.add(:idempotency_header, 'must name a dedicated idempotency header')
      end
    end
  end
end
