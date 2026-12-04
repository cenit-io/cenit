require 'stringio'

module Cenit
  class IngestionBodyLimit
    MAX_BYTES = 5 * 1024 * 1024
    PATH = %r{\A/api/v3/[^/]+/[^/]+/[^/]+/digest/ingest(?:\.[^/]+)?/?\z}
    BODY_KEY = 'cenit.ingestion_body'

    def initialize(app)
      @app = app
    end

    def call(env)
      path = env['PATH_INFO'].to_s.squeeze('/')
      if env['REQUEST_METHOD'] == 'POST' && PATH.match?(path)
        return reject(env) if env['CONTENT_LENGTH'].to_i > MAX_BYTES

        stream = env['rack.input']
        body = stream&.read(MAX_BYTES + 1).to_s
        return reject(env) if body.bytesize > MAX_BYTES

        env[BODY_KEY] = body
        env['rack.input'] = StringIO.new(body)
      end
      @app.call(env)
    end

    private

    def reject(env)
      origin = env['HTTP_ORIGIN'] || Cenit.homepage
      [413, { 'content-type' => 'application/json', 'access-control-allow-origin' => origin, 'vary' => 'Origin' },
       ['{"error":"payload_too_large"}']]
    end
  end
end
