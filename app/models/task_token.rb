class TaskToken < Cenit::BasicToken
  include Cenit::TenantToken

  belongs_to :user, class_name: Cenit::MultiTenancy.user_model_name, inverse_of: nil
  belongs_to :task, class_name: Setup::Task.to_s, inverse_of: nil

  field :execution_oauth_scope, type: String
end
