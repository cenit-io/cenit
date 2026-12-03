module Setup
  class DataIngestionTask < Task
    build_in_data_type

    def auto_description
      'Importing records'
    end

    def can_retry?
      false
    end

    def queue_execution
      execution = Setup::Execution.where(id: id, task: self).first ||
        Setup::Execution.create!(id: id, task: self)
      set(current_execution_id: execution.id)
      execution
    end

    def run(message)
      ingestion = DataIngestion.where(id: message.fetch('ingestion_id'), tenant_id: Tenant.current.id).first
      return unless ingestion

      ingestion.work(current_execution.id)
    end
  end
end
