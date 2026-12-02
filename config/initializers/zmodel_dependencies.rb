# Dependencies outside app/models/concerns/setup/
require 'csv'
require 'cgi'
require Rails.root.join('lib', 'mongoff', 'grid_fs', 'file_formatter.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'dynamic_validators.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'models.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'cenit', 'access.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'schema_handler.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'data_type_parser.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'orm_model_aware.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'event_lookup.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'schema_model_aware.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'build_in_data_type.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'cenit_unscoped.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'account_scoped.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'cenit_scoped.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'cross_origin', 'cenit_document.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'cross_origin_shared.rb').to_s

# Core Concerns (Dependencies)

require Rails.root.join('app', 'models', 'setup', 'custom_title.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'namespace_named.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'class_hierarchy_aware.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'shared_editable.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'slug.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'changed_if.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'model_configurable.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'build_in.rb').to_s

# Custom Validators
require Rails.root.join('lib', 'mongoid', 'validatable', 'non_blank_numericality_validator.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'shared_configurable.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'data_type_config.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'data_type.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'bindings.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'share_with_bindings.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'setup', 'hash_field.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'json_metadata.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'authorization_handler.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'with_template_parameters.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'with_source_options.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'fields_inspection.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'parameter.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'number_generator.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'token_generator.rb').to_s
require Rails.root.join('app', 'models', 'concerns', 'credentials_generator.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'connection_config.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'validator.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'custom_validator.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'triggers_formatter.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'setup', 'snippet_code.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'json_data_type.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'format_validator.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'validator.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'snippet.rb').to_s

# Parsers & Handlers
require Rails.root.join('app', 'models', 'concerns', 'setup', 'class_model_parser.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'cenit', 'access.rb').to_s

require Rails.root.join('lib', 'mongoff', 'grid_fs', 'file_stuff.rb').to_s
require Rails.root.join('lib', 'edi', 'filler.rb').to_s

require Rails.root.join('app', 'models', 'setup', 'build_in.rb').to_s

require Rails.root.join('app', 'models', 'concerns', 'account_scoped.rb').to_s
require Rails.root.join('app', 'models', 'setup', 'instance_model_parser.rb').to_s

# Topological sort for Setup concerns
requires = Dir.glob(Rails.root.join('app', 'models', 'concerns', 'setup', '*.rb')).map(&:to_s)
max_passes = 20
pass = 0

while requires.any? && pass < max_passes
  pass += 1
  failed = []
  requires.each do |f|
    begin
      require f
    rescue NameError, LoadError
      failed << f
    end
  end
  break if failed.empty? || failed.size == requires.size
  requires = failed
end

# Report failures (and potentially error out)
if requires.any?
  warn "DEBUG: Could not load the following files after #{pass} passes: #{requires.inspect}"
  requires.each do |f|
    begin
      require f
    rescue NameError, LoadError => e
      warn "DEBUG: Final attempt failed for #{f}: #{e.message}"
    end
  end
end

%w(
  namespace
  data_type
  schema
  webhook
  algorithm
  task
  authorization
  connection

  translator
  flow_config
  github_issue_destination
  github_issue_publication
  flow
  flow_record_result
  system_notification
  base_oauth_authorization
  oauth2_authorization
).each do |model|
  begin
    require Rails.root.join('app', 'models', 'setup', "#{model}.rb").to_s
  rescue LoadError
    warn "DEBUG: Could not load app/models/setup/#{model}.rb"
  end
end
