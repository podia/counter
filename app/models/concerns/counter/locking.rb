# Persists missing scoped counter rows atomically before acquiring a row lock,
# so concurrent increment!, decrement!, recalc!, reset!, calculate!, and
# correct! calls on the same parent serialize instead of racing on INSERT
# against the unique (parent_type, parent_id, name) index.
#
# Global counters (where parent_type and parent_id are nil) fall back to
# ActiveRecord's default lock! because SQL unique indexes treat NULL values
# as distinct.
module Counter::Locking
  extend ActiveSupport::Concern

  SCOPED_IDENTITY_ATTRIBUTES = %w[parent_type parent_id name].freeze

  def lock!(lock = true)
    return super unless new_record? && scoped_identity_present?

    if self.class.current_preventing_writes
      raise ActiveRecord::ReadOnlyError, "Lock query attempted while in readonly mode"
    end

    ensure_no_unpersisted_changes!
    ensure_persisted_and_locked!(lock)
  end

  private

  def scoped_identity_present?
    parent_type.present? && parent_id.present? && name.present?
  end

  def ensure_no_unpersisted_changes!
    unpersisted_changes = changed - SCOPED_IDENTITY_ATTRIBUTES
    return if unpersisted_changes.empty?

    raise(<<~MSG.squish)
      Locking a record with unpersisted changes is not supported. Use
      `save` to persist the changes, or `reload` to discard them
      explicitly.
      Changed attributes: #{unpersisted_changes.map(&:inspect).join(", ")}.
    MSG
  end

  def existing_counter_row?
    return false unless scoped_identity_present?

    self.class.uncached { self.class.unscoped.where(parent_type:, parent_id:, name:).exists? }
  end

  def ensure_persisted_and_locked!(lock)
    loaded_parent = association(:parent).target if association(:parent).loaded?

    2.times do
      row_id = ensure_counter_row_id
      next unless row_id

      self.id = row_id
      begin
        reload(lock: lock)
        association(:parent).target = loaded_parent if loaded_parent
        return self
      rescue ActiveRecord::RecordNotFound
        self.id = nil
      end
    end

    raise ActiveRecord::RecordNotFound,
      "Couldn't lock Counter::Value(#{parent_type}, #{parent_id}, #{name}); " \
      "under REPEATABLE READ or SERIALIZABLE isolation a concurrently inserted row may not be visible to this transaction"
  end

  def ensure_counter_row_id
    inserted_id = self.class.with_connection do |connection|
      if connection.supports_insert_on_duplicate_skip?
        insert_options = {}
        insert_options[:unique_by] = %i[parent_type parent_id name] if connection.supports_insert_conflict_target?
        result = self.class.insert({parent_type:, parent_id:, name:, value: 0.0}, **insert_options)
        result.rows.first&.first if connection.supports_insert_returning?
      else
        begin
          self.class.create!(parent_type:, parent_id:, name:, value: 0.0).id
        rescue ActiveRecord::RecordNotUnique
          nil
        end
      end
    end

    inserted_id ||
      self.class.uncached { self.class.unscoped.where(parent_type:, parent_id:, name:).pick(:id) }
  end
end
