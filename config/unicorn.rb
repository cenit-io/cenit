# Set your full path to application.

app_dir = File.expand_path('../../', __FILE__)
shared_dir = File.expand_path('../../../shared/', __FILE__)
app_name = "cenit"

# Set unicorn options
config =
  begin
    require 'psych'
    Psych.load(File.read("#{app_dir}/config/application.yml"))
  rescue
    {}
  end
listen 8080
worker_processes (ENV['UNICORN_WORKERS'] || config['UNICORN_WORKERS'] || 5).to_i
preload_app config.key?('UNICORN_PRELOAD') ? config['UNICORN_PRELOAD'].to_b : true
timeout config['UNICORN_TIMEOUT'] || 240

GC.respond_to?(:copy_on_write_friendly=) and GC.copy_on_write_friendly = true

# Fill path to your app
working_directory app_dir

# Set up socket location
listen "#{shared_dir}/sockets/unicorn.#{app_name}.sock", backlog: 64

# Loging
if ENV['RAILS_LOG_TO_STDOUT']
  logger Logger.new(STDOUT)
else
  stderr_path "#{shared_dir}/log/unicorn.#{app_name}.stderr.log"
  stdout_path "#{shared_dir}/log/unicorn.#{app_name}.stdout.log"
end

# Set master PID location
pid "#{shared_dir}/pids/unicorn.#{app_name}.pid"

before_fork do |server, worker|
  Cenit::Rabbit.close
  defined?(ActiveRecord::Base) and ActiveRecord::Base.connection.disconnect!
  old_pid = "#{server.config[:pid]}.oldbin"
  if File.exist?(old_pid) && server.pid != old_pid
    begin
      sig = (worker.nr + 1) >= server.worker_processes ? :QUIT : :TTOU
      Process.kill(sig, File.read(old_pid).to_i)
    rescue Errno::ENOENT, Errno::ESRCH
      # someone else did our job for us
    end
  end
  sleep 1
  # The preloaded MongoDB session pool must not be shared across workers.
  Mongoid.disconnect_clients if defined?(Mongoid)
end

after_fork do |server, worker|
  Mongoid::Clients.clients.each_value(&:reconnect) if defined?(Mongoid)
  defined?(ActiveRecord::Base) and ActiveRecord::Base.establish_connection
  defined?(Rails) and Rails.cache.respond_to?(:reconnect) and Rails.cache.reconnect

  Cenit::Rabbit.init

  puts "Initializing Unicorn #{worker.nr}"

  if worker.nr.zero?
    puts "Initializing Unicorn Worker ZERO..."

    unless ENV['SKIP_DB_INITIALIZATION'].to_b
      Tenant.all.each do |tenant|
        tenant.switch do
          Setup::Scheduler.activated.each(&:start)
        end
      end
    end

    puts "Initializing scheduler..."

    scheduler = Cenit::Rabbit.start_scheduler
    data_sink = Cenit::Hook.start
    unless scheduler || data_sink || ENV['CENIT_EXTERNAL_RABBIT_WORKER'].to_b
      Cenit::Rabbit.start_consumer
    end
  elsif worker.nr <= Cenit.maximum_unicorn_consumers && !ENV['CENIT_EXTERNAL_RABBIT_WORKER'].to_b
    puts "Starting consumer on Unicorn Worker..."
    Cenit::Rabbit.start_consumer
  end
end

before_exec do |server|
  ENV['BUNDLE_GEMFILE'] = "#{app_dir}/Gemfile"
end
