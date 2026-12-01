module Setup
  class RubyActionExecution < AlgorithmExecution
    class Unavailable < StandardError; end
    class TimedOut < StandardError; end
    class Failed < StandardError; end

    WAIT_SECONDS = 15

    build_in_data_type.excluding(:response_json)

    field :response_json, type: String

    def self.request(algorithm, input)
      unless Tenant.current && User.current && algorithm.tenant_id == Tenant.current.id &&
          Ability.new(User.current).can?(:read, algorithm)
        raise CanCan::AccessDenied
      end

      input = Cenit::Utility.json_value_of(input)
      if JSON.generate(input).bytesize > Cenit::IsolatedRubyRunner::MAX_INPUT_BYTES
        raise Failed, 'Ruby action input is too large'
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT_SECONDS
      execution = process(algorithm_id: algorithm.id.to_s, input: input,
                          expires_at: Time.now.to_f + WAIT_SECONDS, asynchronous: true)
      raise Unavailable, 'Ruby action worker is unavailable' unless execution.is_a?(Setup::Execution)

      loop do
        case execution.reload.status
        when :completed
          task = execution.task
          response = task.response_json
          raise Failed, 'Ruby action result is unavailable' if response.nil?

          task.unset(:response_json)
          return JSON.parse(response)
        when :failed, :broken, :unscheduled
          raise Failed, 'Ruby action execution failed'
        end

        if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          raise TimedOut, 'Ruby action worker did not respond in time'
        end
        sleep 0.1
      end
    end

    def run(message)
      expires_at = message.fetch(:expires_at)
      raise TimedOut, 'Ruby action request expired' if Time.now.to_f >= expires_at

      algorithm = agent_from_msg
      raise Failed, 'Ruby action requires a saved Ruby algorithm' unless algorithm&.language == :ruby

      response = JSON.generate(algorithm.run(message.fetch(:input)))
      raise TimedOut, 'Ruby action request expired' if Time.now.to_f >= expires_at

      set(response_json: response)
    end
  end
end
