module Setup
  class FlowRecordResult
    include CenitScoped

    STATUSES = %w[succeeded rejected].freeze

    build_in_data_type.and(properties: { status: { enum: STATUSES } })

    deny :create, :update, :delete

    belongs_to :execution, class_name: 'Setup::Execution', inverse_of: :record_results
    belongs_to :flow, class_name: 'Setup::Flow', inverse_of: nil
    belongs_to :source_data_type, class_name: 'Setup::DataType', inverse_of: nil

    field :source_id, type: String
    field :status, type: String

    index({ execution_id: 1, source_data_type_id: 1, source_id: 1 }, unique: true)

    validates_presence_of :execution, :flow, :source_data_type, :source_id
    validates_inclusion_of :status, in: STATUSES
  end
end
