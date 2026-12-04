require 'digest'

module Setup
  # Global outbox. All API and worker lookups explicitly include the tenant.
  class DataIngestion
    include Mongoid::Document
    include Mongoid::Timestamps

    MAX_BYTES = Cenit::IngestionBodyLimit::MAX_BYTES
    MAX_RECORDS = 500
    CONTENT_TYPES = %w[application/json application/xml].freeze
    RETENTION = 30.days
    DISPATCH_INTERVAL = 5.minutes
    WORKER_LEASE = 15.minutes

    class InvalidPayload < StandardError; end
    class Conflict < StandardError; end

    field :_id, type: String
    field :tenant_id, type: BSON::ObjectId
    field :application_id, type: BSON::ObjectId
    field :data_type_id, type: BSON::ObjectId
    field :actor_id, type: BSON::ObjectId
    field :grant_id, type: BSON::ObjectId
    field :access_token_id, type: BSON::ObjectId
    field :submitted_scope, type: String
    field :fingerprint, type: String
    field :media_type, type: String
    field :payload, type: BSON::Binary
    field :total, type: Integer
    field :status, type: String, default: 'pending'
    field :results, type: Array, default: []
    field :active_position, type: Integer
    field :execution_id, type: BSON::ObjectId
    field :claim, type: String
    field :dispatch_at, type: Time
    field :lease_until, type: Time
    field :expires_at, type: Time

    index({ status: 1, dispatch_at: 1 })
    index({ status: 1, lease_until: 1 })
    index({ expires_at: 1 }, expire_after_seconds: 0)

    class << self
      def tenant_member?(actor, tenant)
        actor && tenant && (actor.super_admin? || actor.owns?(tenant) || actor.member_account_ids.include?(tenant.id))
      end

      def parse(body, media_type)
        case media_type
        when 'application/json'
          input = JSON.parse(body)
          records = input['records'] if input.is_a?(Hash)
          unless records.is_a?(Array) && records.length.between?(1, MAX_RECORDS) &&
                 records.all? { |record| record.is_a?(Hash) }
            raise InvalidPayload, "Expected 1 to #{MAX_RECORDS} record objects in records"
          end
          records
        when 'application/xml'
          document = Nokogiri::XML(body) { |config| config.strict.nonet }
          raise InvalidPayload, 'XML must contain a document without a DTD' unless document.root && !document.internal_subset

          [document]
        end
      rescue JSON::ParserError, Nokogiri::XML::SyntaxError
        raise InvalidPayload, "Malformed #{media_type} document"
      end

      def accept(tenant:, actor:, token:, grant:, data_type:, key:, media_type:, body:)
        identity = [tenant.id, token.application_id.id, data_type.id, key].map(&:to_s)
        id = Digest::SHA256.hexdigest(identity.to_json)
        fingerprint = Digest::SHA256.hexdigest(media_type.b + "\0".b + body.b)
        if (existing = where(id: id, tenant_id: tenant.id).first)
          return existing.check_fingerprint!(fingerprint)
        end

        total = parse(body, media_type).length
        create!(
          id: id, tenant_id: tenant.id, application_id: token.application_id.id, data_type_id: data_type.id,
          actor_id: actor.id, access_token_id: token.id, grant_id: grant.id, submitted_scope: grant.scope,
          fingerprint: fingerprint, media_type: media_type, payload: BSON::Binary.new(body.b),
          total: total, dispatch_at: Time.current
        )
      rescue Mongo::Error::OperationFailure => error
        raise unless error.code == 11_000

        (where(id: id, tenant_id: tenant.id).first || raise).check_fingerprint!(fingerprint)
      end

      def reconcile
        unless @indexes_ready
          create_indexes
          @indexes_ready = true
        end
        now = Time.current
        where(status: 'running', :lease_until.lte => now).limit(20).each(&:expire_worker)
        where(status: 'pending', :dispatch_at.lte => now).order_by(dispatch_at: :asc).limit(20).each(&:dispatch)
      end
    end

    def check_fingerprint!(value)
      raise Conflict, 'Idempotency-Key was already used with different content' if value != fingerprint

      self
    end

    def result
      counts = results.group_by { |entry| entry.fetch('status') }.transform_values(&:length)
      {
        id: id, status: status, execution_id: execution_id&.to_s, total: total,
        succeeded: counts.fetch('succeeded', 0), failed: counts.fetch('failed', 0),
        review_required: counts.fetch('review_required', 0), unprocessed: total - results.length,
        results: results
      }
    end

    def dispatch
      query = self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'pending',
                                         dispatch_at: { '$lte' => Time.current })
      return unless query.find_one_and_update('$set' => { dispatch_at: DISPATCH_INTERVAL.from_now })

      tenant = Tenant.where(id: tenant_id).first
      return finish_pending unless tenant

      tenant.switch do
        token, actor, grant, data_type = authorization
        if authorized?(token, actor, grant, data_type)
          previous_user = User.current
          previous_scope = Cenit::OauthScope.current
          begin
            User.current = actor
            Cenit::OauthScope.current = Cenit::OauthScope.new(submitted_scope)
            # The receipt ID fixes the task identity even if dispatch is interrupted.
            task_id = BSON::ObjectId.from_string(id[0, 24])
            task = DataIngestionTask.find_or_create_by!(id: task_id) do |instance|
              instance.message = { ingestion_id: id }
            end
            execution = DataIngestionTask.process(task: task, ingestion_id: id, durable_delivery: true)
            if execution.is_a?(Setup::Execution)
              self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'pending').update_one(
                '$set' => { execution_id: execution.id }, '$unset' => { dispatch_at: '' }
              )
            end
          ensure
            User.current = previous_user
            Cenit::OauthScope.current = previous_scope
          end
        else
          finish_pending
        end
      end
    rescue StandardError => error
      Rails.logger.warn("Ingestion dispatch deferred (#{error.class})")
    end

    def work(execution_id)
      worker_claim = SecureRandom.uuid
      query = self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'pending')
      return unless query.find_one_and_update(
        '$set' => { status: 'running', claim: worker_claim, lease_until: WORKER_LEASE.from_now,
                    execution_id: execution_id }
      )

      query = self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'running', claim: worker_claim)
      records = self.class.parse(payload.data, media_type)
      records.each_with_index do |input, index|
        token, actor, grant, data_type = authorization
        unless actor&.id == User.current&.id && authorized?(token, actor, grant, data_type)
          finish(query, 'failed')
          return
        end
        return unless query.find_one_and_update(
          '$set' => { active_position: index, lease_until: WORKER_LEASE.from_now }
        )

        entry = create_record(data_type, input, actor, grant).merge('position' => index)
        return unless query.find_one_and_update(
          '$push' => { results: entry }, '$unset' => { active_position: '' }
        )
      end
      reload
      finish(query, results.any? { |entry| entry['status'] == 'failed' } ? 'completed_with_errors' : 'completed')
    end

    def expire_worker
      query = self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'running', claim: claim,
                                         lease_until: { '$lte' => Time.current }, active_position: active_position)
      update = terminal_update(active_position.nil? ? 'failed' : 'needs_review')
      unless active_position.nil?
        update['$push'] = { results: { position: active_position, status: 'review_required',
                                       errors: { '$' => ['Confirm whether this record was saved before resubmitting'] } } }
      end
      query.update_one(update)
    end

    private

    def authorization
      token = Cenit::OauthAccessToken.where(id: access_token_id, tenant_id: tenant_id).first
      actor = token&.user
      grant = Cenit::OauthAccessGrant.where(id: grant_id, application_id_id: application_id).first
      [token, actor, grant, DataType.where(id: data_type_id).first]
    end

    def authorized?(token, actor, grant, data_type)
      return false unless token&.alive? && token.application_id_id == application_id && actor&.id == actor_id && grant && data_type
      return false unless self.class.tenant_member?(actor, Account.current)
      return false if actor.read_only_in?(Account.current)

      ability = Ability.new(actor)
      model = data_type.records_model
      ability.can?(:digest, data_type) && ability.can?(:create, model) &&
        scopes_allow?(grant, :digest, DataType) && scopes_allow?(grant, :create, model)
    end

    def scopes_allow?(grant, action, model)
      Cenit::OauthScope.new(submitted_scope).can?(action, model) && grant.oauth_scope.can?(action, model)
    end

    def create_record(data_type, input, actor, grant)
      parser = Api::V3::ApiController::Parser.new(data_type)
      options = {
        add_new: true, inspect_fields: !User.super_access?,
        create_callback: -> model {
          unless Ability.new(actor).can?(:create, model) && scopes_allow?(grant, :create, model)
            raise InvalidPayload, 'Creation of a referenced record is forbidden'
          end
        },
        update_callback: -> _record { raise InvalidPayload, 'Ingestion cannot update an existing record' }
      }
      # Check the constructed record before invoking the save path.
      begin
        record = if media_type == 'application/json'
                   parser.new_from_json(input, options)
                 else
                   ActiveSupport::XmlMini.with_backend('Nokogiri') { parser.new_from_xml(input, options) }
                 end
      rescue StandardError => error
        Rails.logger.info("Ingestion record rejected by parser (#{error.class})")
        return { 'status' => 'failed', 'errors' => { '$' => ['Record does not match the Data Type'] } }
      end

      if record&.new_record? && Cenit::Utility.save(record, options.merge(bind_references: { if: CommonParser::EDI_PARSED_RECORD }))
        { 'status' => 'succeeded', 'record_id' => record.id.to_s }
      else
        errors = {}
        record&.errors&.details&.first(12)&.each do |field, details|
          errors[field.to_s] = details.first(5).map { |detail| detail.fetch(:error, :invalid).to_s.byteslice(0, 80) }
        end
        errors['$'] = ['Record could not be saved'] if errors.empty?
        { 'status' => 'failed', 'errors' => errors }
      end
    end

    def finish_pending
      self.class.collection.find(_id: id, tenant_id: tenant_id, status: 'pending').update_one(terminal_update('failed'))
    end

    def finish(query, state)
      query.update_one(terminal_update(state))
    end

    def terminal_update(state)
      {
        '$set' => { status: state, expires_at: RETENTION.from_now },
        '$unset' => { active_position: '', payload: '', lease_until: '', dispatch_at: '', claim: '' }
      }
    end
  end
end
