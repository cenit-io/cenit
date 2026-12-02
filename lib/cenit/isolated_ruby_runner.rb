require 'json'
require 'open3'
require 'securerandom'
require 'timeout'

module Cenit
  class IsolatedRubyRunner
    class Error < StandardError; end
    class DeadlineExceeded < Error; end

    MAX_CODE_BYTES = 64 * 1024
    MAX_INPUT_BYTES = 1024 * 1024
    MAX_OUTPUT_BYTES = 1024 * 1024
    MAX_LOOKUPS = 16
    MAX_LOOKUP_RESPONSE_BYTES = 16 * 1024
    COMMAND_TIMEOUT = 10

    def self.run(code:, source:, algorithms: {}, &lookup)
      new.run(code: code, source: source, algorithms: algorithms, &lookup)
    end

    def run(code:, source:, algorithms: {}, &lookup)
      image = ENV['CENIT_RUBY_SANDBOX_IMAGE']
      if image.nil? || image.empty?
        raise Error, 'Configure CENIT_RUBY_SANDBOX_IMAGE to run an isolated Ruby conversion'
      end
      raise Error, 'Ruby script is too large' if code.bytesize > MAX_CODE_BYTES

      input = JSON.generate(code: code, source: source, lookup: !!lookup, algorithms: algorithms)
      raise Error, 'Ruby conversion input is too large' if input.bytesize > MAX_INPUT_BYTES

      name = "cenit-ruby-conversion-#{SecureRandom.hex(12)}"
      output, status = capture(container_command(name, image), input, COMMAND_TIMEOUT, &lookup)
      raise Error, "Isolated Ruby conversion failed (exit status #{status.exitstatus})" unless status.success?

      attributes = JSON.parse(output)
      raise Error, 'Isolated Ruby conversion must return a JSON object' unless attributes.is_a?(Hash)

      attributes
    rescue DeadlineExceeded
      raise Error, 'Isolated Ruby conversion exceeded its time limit'
    rescue JSON::ParserError
      raise Error, 'Isolated Ruby conversion returned invalid JSON'
    rescue JSON::GeneratorError, EncodingError
      raise Error, 'Isolated Ruby conversion input could not be encoded as JSON'
    rescue SystemCallError, IOError
      raise Error, 'Could not communicate with the isolated Ruby runtime'
    ensure
      remove_container(name) if name && !status
    end

    private

    def container_command(name, image)
      [
        'docker', 'run', '--rm', '--interactive', '--init', '--pull=never',
        "--name=#{name}", '--runtime=runsc', '--network=none', '--ipc=none',
        '--read-only', '--user=65534:65534', '--cap-drop=ALL',
        '--security-opt=no-new-privileges', '--memory=128m', '--memory-swap=128m',
        '--cpus=1', '--pids-limit=128', '--ulimit=core=0:0', '--log-driver=none',
        '--', image
      ]
    end

    def capture(command, input, seconds, &lookup)
      stdin, stdout, waiter = Open3.popen2(*command, err: File::NULL)
      stdin.sync = true
      Timeout.timeout(seconds, DeadlineExceeded) do
        output =
          if lookup
            stdin.puts(input)
            exchange_lookup_messages(stdin, stdout, &lookup)
          else
            stdin.write(input)
            stdin.close
            stdout.read(MAX_OUTPUT_BYTES + 1) || ''
          end
        raise Error, 'Isolated Ruby conversion output is too large' if output.bytesize > MAX_OUTPUT_BYTES

        [output, waiter.value]
      end
    ensure
      stdin&.close unless stdin&.closed?
      stdout&.close unless stdout&.closed?
      if waiter&.alive?
        begin
          Process.kill('KILL', waiter.pid)
        rescue Errno::ESRCH
          # The command exited while its status was being collected.
        end
        waiter.join(1)
      end
    end

    def exchange_lookup_messages(stdin, stdout)
      count = 0
      while (line = stdout.gets(MAX_OUTPUT_BYTES + 1))
        raise Error, 'Isolated Ruby conversion output is too large' if line.bytesize > MAX_OUTPUT_BYTES
        message = JSON.parse(line)
        if message.is_a?(Hash) && message.keys == ['result']
          stdin.close
          raise Error, 'Unexpected output after isolated Ruby result' unless stdout.read(1).nil?

          return JSON.generate(message['result'])
        end
        unless message.is_a?(Hash) && message.keys == ['lookup']
          raise Error, 'Invalid isolated Ruby lookup request'
        end
        count += 1
        raise Error, 'Isolated Ruby conversion exceeded its lookup limit' if count > MAX_LOOKUPS

        response = JSON.generate(value: yield(message['lookup']))
        raise Error, 'Isolated Ruby lookup response is too large' if response.bytesize > MAX_LOOKUP_RESPONSE_BYTES

        stdin.puts(response)
      end
      ''
    end

    def remove_container(name)
      capture(['docker', 'rm', '--force', name], '', 2)
    rescue DeadlineExceeded, SystemCallError, IOError
      # The runner image has its own deadline if the Docker client is unavailable.
    end
  end
end
