module Setup
  class SharedCollectionPull < Setup::BasePull
    include PullingField

    agent_field :shared_collection

    build_in_data_type

    pulling :shared_collection, class: Setup::CrossSharedCollection

    def run(message)
      fail 'No shared collection to pull' unless shared_collection
      super
    end

    protected

    def prepare_pull_request(options)
      parameters = options[:pull_parameters] || {}
      self.class.pull_request(source_collection_data(parameters),
                              options.merge(include_shared_ids: shared_collection.installed?))
          .merge(shared_collection_name: shared_collection.name)
    end

    def apply_pull_request(review, message)
      # Apply the saved preview, not a newer catalog revision or changed parameters.
      result = self.class.pull({ name: review.fetch(:shared_collection_name) }, review)
      if (id = result.dig(:collection, :id)) && result[:errors].blank? &&
         (collection = Setup::Collection.where(id: id).first)
        shared_collection.pulled(collection: collection, install: ask_for_install? && message[:install].to_b)
      end
      result
    end

    def source_collection_data(parameters = {})
      shared_collection.data_with(parameters).merge(
        'name' => shared_collection.name, 'title' => shared_collection.title, 'readme' => shared_collection.readme
      )
    end

    def ask_for_install?
      ::User.super_access? && !shared_collection.installed?
    end

  end
end
