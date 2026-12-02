require 'digest'
require 'json'
require 'net/http'
require 'securerandom'
require 'timeout'

module Cenit
  class GithubIssuePublisher
    class Error < StandardError; end

    HOST = 'api.github.com'
    MARKER = /\n\n<!-- cenit:issue revision=(\d+) sha256=([a-f0-9]{64}) -->\n(.*?)\n<!-- \/cenit:issue -->\s*\z/m
    LEASE_TTL = 60_000
    REQUEST_BUDGET = 20
    RELEASE = "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end".freeze

    def initialize(destination)
      @destination = destination
    end

    def publish(payload)
      revision, body, labels = projection(payload)
      fingerprint = Digest::SHA256.hexdigest(JSON.generate([body, labels]))
      with_destination_lock do
        scope = Setup::GithubIssuePublication.where(destination: @destination.address)
        publication = scope.find_or_initialize_by(id: Digest::SHA256.hexdigest("#{@destination.address}:#{revision}"))
        if publication.persisted? && publication.fingerprint != fingerprint
          raise Error, 'Conflicting GitHub projection for the same revision'
        end
        if publication.status == 'published'
          next :duplicate
        elsif publication.status == 'stale'
          next :stale
        end

        publication.assign_attributes(destination: @destination.address, revision: revision, fingerprint: fingerprint)
        if (latest = scope.where(status: 'published', :revision.gt => revision).desc(:revision).first)
          publication.update!(status: 'stale', issue_id: latest.issue_id)
          next :stale
        end

        issue = request_issue(Net::HTTP::Get)
        raise Error, 'GitHub destination is not an issue' if issue['pull_request'] || issue.fetch('number') != @destination.issue_number

        current_body = issue['body'].to_s
        current_labels = issue.fetch('labels').map { |label| label.fetch('name') }
        marker = MARKER.match(current_body)
        current_revision = marker ? Integer(marker[1], 10) : 0
        if current_revision > revision
          publication.update!(status: 'stale', issue_id: issue.fetch('id'))
          next :stale
        end

        next_labels = if @destination.label_prefix.present?
          (current_labels.reject { |label| label.start_with?(@destination.label_prefix) } + labels).uniq.sort
        else
          current_labels.sort
        end
        base = marker ? current_body[0...marker.begin(0)] : current_body
        next_body = "#{base}\n\n<!-- cenit:issue revision=#{revision} sha256=#{fingerprint} -->\n#{body}\n<!-- /cenit:issue -->"
        if current_revision == revision
          unless marker[2] == fingerprint && current_body == next_body && current_labels.sort == next_labels
            raise Error, 'GitHub issue conflicts with the pending revision'
          end

          publication.update!(status: 'published', reconciled: true, issue_id: issue.fetch('id'))
          next :duplicate
        end

        # Resolve an older ambiguous PATCH before a newer request can overtake it.
        if scope.where(status: 'pending', :revision.lt => revision, :revision.gt => current_revision).exists?
          raise Error, 'An earlier GitHub publication is awaiting reconciliation'
        end

        publication.update!(status: 'pending', attempts: publication.attempts + 1, issue_id: issue.fetch('id'))
        verify_lease!
        response = request_issue(Net::HTTP::Patch, body: next_body, labels: next_labels)
        unless response.fetch('id') == issue.fetch('id') && response.fetch('body') == next_body &&
               response.fetch('labels').map { |label| label.fetch('name') }.sort == next_labels
          raise Error, 'GitHub returned an unexpected issue update'
        end

        publication.update!(status: 'published')
        :published
      end
    end

    private

    def projection(payload)
      unless payload.is_a?(Hash) && (payload.keys - %w[revision body labels]).empty?
        raise Error, 'Expected a GitHub issue projection'
      end
      revision = payload['revision']
      body = payload['body']
      labels = payload.fetch('labels', [])
      unless revision.is_a?(Integer) && revision.positive? && revision.bit_length <= 63 &&
             body.is_a?(String) && body.bytesize <= 16_384 && !body.include?('<!-- cenit:issue') &&
             !body.include?('<!-- /cenit:issue') && labels.is_a?(Array) && labels.size <= 20 &&
             labels.all? { |label| label.is_a?(String) && label.bytesize <= 50 &&
               @destination.label_prefix.present? && label.start_with?(@destination.label_prefix) }
        raise Error, 'Invalid revision, body or managed issue labels'
      end

      [revision, body, labels.uniq.sort]
    end

    def with_destination_lock
      @lock_key = "cenit:github-issue:#{Account.current.id}:#{@destination.address}"
      @lease = SecureRandom.hex(24)
      redis = Cenit::Redis.client
      raise Error, 'GitHub publications require Redis' unless redis
      raise Error, 'GitHub destination is busy' unless redis.set(@lock_key, @lease, nx: true, px: LEASE_TTL)

      begin
        Timeout.timeout(REQUEST_BUDGET) { yield }
      ensure
        redis.eval(RELEASE, keys: [@lock_key], argv: [@lease])
      end
    end

    def verify_lease!
      unless Cenit::Redis.get(@lock_key) == @lease && Cenit::Redis.pttl(@lock_key) > REQUEST_BUDGET * 1000
        raise Error, 'GitHub destination lease expired'
      end
    end

    def request_issue(method, body = nil)
      token = JSON.parse(ENV.fetch('CENIT_GITHUB_ISSUE_TOKENS', '{}'))["#{Account.current.id}/#{@destination.id}"]
      raise Error, 'Missing worker GitHub credential for destination' unless token.is_a?(String) && token.present?

      request = method.new("/repos/#{@destination.repository}/issues/#{@destination.issue_number}")
      request['Accept'] = 'application/vnd.github+json'
      request['Authorization'] = "Bearer #{token}"
      request['X-GitHub-Api-Version'] = '2022-11-28'
      request['User-Agent'] = 'Cenit-GitHub-Issue-Publisher'
      if body
        request['Content-Type'] = 'application/json'
        request.body = JSON.generate(body)
      end
      http = Net::HTTP.new(HOST, 443, nil)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = http.read_timeout = http.write_timeout = 5
      http.max_retries = 0
      response = http.request(request)
      raise Error, "GitHub issue request returned HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    end
  end
end
