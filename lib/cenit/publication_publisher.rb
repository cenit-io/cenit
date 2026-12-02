require 'digest'
require 'json'
require 'securerandom'
require 'timeout'
require 'cenit/publication_http'

module Cenit
  class PublicationPublisher
    class Error < StandardError; end

    LEASE_TTL = 60_000
    REQUEST_BUDGET = 20
    RELEASE = "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end".freeze

    def initialize(destination)
      @destination = destination
      @transport = PublicationHttp.new(destination)
    end

    def publish(payload)
      revision, data = projection(payload)
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(canonical(data)))
      with_destination_lock do
        scope = Setup::Publication.where(destination: @destination.address)
        key = Digest::SHA256.hexdigest("#{@destination.address}:#{revision}")
        publication = scope.find_or_initialize_by(id: key)
        if publication.persisted? && publication.fingerprint != fingerprint
          raise Error, 'Conflicting publication data for the same revision'
        end
        next :duplicate if publication.status == 'published'
        next :stale if publication.status == 'stale'

        publication.assign_attributes(destination: @destination.address, revision: revision, fingerprint: fingerprint)
        if (latest = scope.where(status: 'published', :revision.gt => revision).desc(:revision).first)
          publication.update!(status: 'stale', remote_reference: latest.remote_reference)
          next :stale
        end

        receipt, remote = @transport.read
        if receipt.fetch('revision') > revision
          publication.update!(status: 'stale', remote_reference: receipt['reference'])
          next :stale
        end

        if receipt.fetch('revision') == revision
          verify_receipt!(receipt, revision, fingerprint)
          publication.update!(status: 'published', reconciled: true, remote_reference: receipt['reference'])
          next :duplicate
        end

        if scope.where(status: 'pending', :revision.lt => revision, :revision.gt => receipt.fetch('revision')).exists?
          raise Error, 'An earlier publication is awaiting reconciliation'
        end
        if publication.status == 'pending' && @destination.idempotency_header.blank?
          raise Error, 'Publication is awaiting remote confirmation'
        end

        publication.update!(status: 'pending', attempts: publication.attempts + 1)
        verify_lease!
        @transport.write({ 'revision' => revision, 'fingerprint' => fingerprint, 'data' => data }, remote, key)
        receipt, = @transport.read
        verify_receipt!(receipt, revision, fingerprint)
        publication.update!(status: 'published', remote_reference: receipt['reference'])
        :published
      end
    end

    private

    def projection(payload)
      if payload.is_a?(Hash) && payload.keys.sort == %w[data revision]
        revision = payload['revision']
        data = payload['data']
        return [revision, data] if revision.is_a?(Integer) && revision.positive? &&
          revision.bit_length <= 63 && JSON.generate(data).bytesize <= PublicationHttp::MAX_BYTES
      end
      raise Error, 'Expected a publication with a positive integer revision and JSON data'
    end

    def canonical(value)
      case value
      when Hash then value.keys.sort.to_h { |key| [key, canonical(value.fetch(key))] }
      when Array then value.map { |element| canonical(element) }
      else value
      end
    end

    def verify_receipt!(receipt, revision, fingerprint)
      unless receipt['revision'] == revision && receipt['fingerprint'] == fingerprint
        raise Error, 'Remote receipt does not confirm the publication revision and fingerprint'
      end
    end

    def with_destination_lock
      @lock_key = "cenit:publication:#{Account.current.id}:#{Digest::SHA256.hexdigest(@destination.address)}"
      @lease = SecureRandom.hex(24)
      redis = Cenit::Redis.client
      raise Error, 'Publications require Redis' unless redis
      raise Error, 'Publication destination is busy' unless redis.set(@lock_key, @lease, nx: true, px: LEASE_TTL)

      begin
        Timeout.timeout(REQUEST_BUDGET) { yield }
      ensure
        redis.eval(RELEASE, keys: [@lock_key], argv: [@lease])
      end
    end

    def verify_lease!
      unless Cenit::Redis.get(@lock_key) == @lease && Cenit::Redis.pttl(@lock_key) > REQUEST_BUDGET * 1000
        raise Error, 'Publication destination lease expired'
      end
    end
  end
end
