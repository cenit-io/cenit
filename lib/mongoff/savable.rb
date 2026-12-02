module Mongoff
  module Savable

    def save(options = {})
      errors.clear
      if destroyed?
        errors.add(:base, 'Destroyed record can not be saved')
        return false
      end
      validate(options)
      if orm_model.persistable? && errors.blank?
        begin
          instance_variable_set(:@discard_event_lookup, true) if options[:discard_events]
          return run_callbacks_and do
            insert_or_update(options)
          end
        end
      end
      errors.blank?
    end

    def insert_or_update(options = {})
      revisioned = orm_model.revisioned?
      if new_record?
        set = attributes
        r = orm_model.collection.insert_one(revisioned ? set.merge('revision' => 1) : set)
        document['revision'] = 1 if revisioned
        unless id == r.inserted_ids[0]
          self.id = r.inserted_ids[0]
        end
        set_not_new_record
      else
        selector = { _id: id }
        previous_revision = document['revision']
        selector[:revision] = previous_revision if revisioned
        query = orm_model.collection.find(selector)
        set = attributes.dup
        unset = {}
        if (doc = query.first)
          doc.keys.each { |key| unset[key] = '' unless set.has_key?(key) }
        end
        if revisioned
          set['revision'] = previous_revision.to_i + 1
          unset.delete('revision')
        end
        update = { '$set' => set }
        if unset.present?
          update['$unset'] = unset
        end
        result = query.update_one(update)
        if revisioned
          unless result.matched_count == 1
            errors.add(:base, 'Record revision changed. Reload the record and retry.')
            return false
          end

          document['revision'] = set['revision']
        end
      end
      true
    end
  end
end
