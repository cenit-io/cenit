module Setup
  class GithubIssueDestination
    include CenitScoped
    include NamespaceNamed

    build_in_data_type.referenced_by(:namespace, :name)

    field :repository, type: String
    field :issue_number, type: Integer
    field :label_prefix, type: String

    attr_readonly :repository, :issue_number, :label_prefix

    validates_format_of :repository, with: /\A[A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9_.-]+\z/
    validates_numericality_of :issue_number, only_integer: true, greater_than: 0
    validates_format_of :label_prefix, with: /\A[A-Za-z0-9_-]+:\z/, allow_blank: true

    def address
      "#{repository.downcase}##{issue_number}"
    end
  end
end
