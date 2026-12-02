module Setup
  class GithubIssuePublication
    include CenitScoped

    STATUSES = %w[pending published stale].freeze

    build_in_data_type.and(properties: { status: { enum: STATUSES } })
    deny :create, :update, :delete

    field :_id, type: String
    field :destination, type: String
    field :revision, type: Integer
    field :fingerprint, type: String
    field :status, type: String
    field :attempts, type: Integer, default: 0
    field :reconciled, type: Mongoid::Boolean, default: false
    field :issue_id, type: Integer

    index({ destination: 1, status: 1, revision: -1 })

    validates_presence_of :destination, :revision, :fingerprint
    validates_inclusion_of :status, in: STATUSES
  end
end
