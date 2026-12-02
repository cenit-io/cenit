require 'liquid'
require 'net/http'
require 'json'

module Cenit
  class PublicationHttp
    class Error < StandardError; end

    MAX_BYTES = 262_144
    HTTP_METHODS = { 'PATCH' => Net::HTTP::Patch, 'POST' => Net::HTTP::Post, 'PUT' => Net::HTTP::Put }.freeze

    module JsonFilter
      def json(value)
        JSON.generate(value)
      end
    end

    LIQUID = Liquid::Environment.build { |environment| environment.register_filter(JsonFilter) }

    def initialize(destination)
      @destination = destination
      @read_uri = destination.endpoint(destination.read_url)
      @write_uri = destination.endpoint(destination.write_url)
      unless @read_uri && @write_uri && [@read_uri.host, @read_uri.port] == [@write_uri.host, @write_uri.port]
        raise Error, 'Publication requires HTTPS endpoints on the same origin'
      end
    end

    def read
      remote = JSON.parse(request(Net::HTTP::Get, @read_uri))
      receipt = if @destination.read_template.present?
        JSON.parse(render(@destination.read_template, 'remote' => remote))
      else
        remote
      end
      unless valid_receipt?(receipt)
        raise Error, 'Invalid remote publication receipt'
      end
      [receipt, remote]
    end

    def write(publication, remote, key)
      body = if @destination.write_template.present?
        render(@destination.write_template, 'publication' => publication, 'remote' => remote, 'key' => key)
      else
        JSON.generate(publication)
      end
      raise Error, 'Publication request is too large' if body.bytesize > MAX_BYTES

      method = HTTP_METHODS.fetch(@destination.write_method)
      request(method, @write_uri, JSON.generate(JSON.parse(body)), key)
    end

    private

    def valid_receipt?(receipt)
      return false unless receipt.is_a?(Hash)

      revision = receipt['revision']
      reference = receipt['reference']
      revision.is_a?(Integer) && revision.between?(0, (2**63) - 1) &&
        (reference.nil? || (reference.is_a?(String) && reference.bytesize <= 512)) &&
        (revision.zero? || (receipt['fingerprint'].is_a?(String) && receipt['fingerprint'].match?(/\A[0-9a-f]{64}\z/)))
    end

    def render(template, locals)
      Liquid::Template.parse(template, environment: LIQUID, error_mode: :strict)
        .render!(locals, strict_variables: true, strict_filters: true)
    end

    def request(method, uri, body = nil, key = nil)
      request = method.new(uri)
      request['Accept'] = 'application/json'
      credential_headers.each { |name, value| request[name] = value }
      if body
        request['Content-Type'] = 'application/json'
        header = @destination.idempotency_header
        request[header] = key if header.present?
        request.body = body
      end

      http = Net::HTTP.new(uri.hostname, uri.port, nil)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = http.read_timeout = http.write_timeout = 5
      http.max_retries = 0
      result = ''.b
      http.request(request) do |response|
        raise Error, "Publication endpoint returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        response.read_body do |chunk|
          raise Error, 'Publication response is too large' if result.bytesize + chunk.bytesize > MAX_BYTES

          result << chunk
        end
      end
      result
    end

    def credential_headers
      credentials = JSON.parse(ENV.fetch('CENIT_PUBLICATION_HEADERS', '{}'))
      headers = credentials.is_a?(Hash) && credentials.fetch("#{Account.current.id}/#{@destination.id}", {})
      valid = headers.is_a?(Hash) && headers.all? do |name, value|
        name.match?(/\A[A-Za-z][A-Za-z0-9-]{0,63}\z/) &&
          !Setup::PublicationDestination::RESERVED_HEADERS.include?(name.downcase) &&
          value.is_a?(String) && !value.match?(/[\x00-\x1f\x7f]/)
      end
      raise Error, 'Invalid publication credential headers' unless valid

      headers
    rescue JSON::ParserError
      raise Error, 'Invalid publication credential configuration'
    end
  end
end
