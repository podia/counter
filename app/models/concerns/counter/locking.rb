# Persists missing scoped counter rows atomically before acquiring a row lock,
# so concurrent increment!, decrement!, recalc!, reset!, calculate!, and
# correct! calls serialize on the same row instead of racing on INSERT against
# the unique (parent_type, parent_id, name) index.
module Counter::Locking
  extend ActiveSupport::Concern

  def lock!(lock = true)
    return super unless new_record? && parent_type.present? && parent_id.present? && name.present?

    if self.class.current_preventing_writes
      raise ActiveRecord::ReadOnlyError, "Lock query attempted while in readonly mode"
    end

    ensure_persisted_and_locked!(lock)
  end

  private

  def existing_counter_row?
    return false unless parent_type.present? && parent_id.present? && name.present?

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

    raise ActiveRecord::RecordNotFound, "Couldn't lock Counter::Value(#{parent_type}, #{parent_id}, #{name})"
  end

  def ensure_counter_row_id
    result = self.class.insert(
      {parent_type:, parent_id:, name:, value: 0.0},
      unique_by: %i[parent_type parent_id name],
      returning: :id
    )

    result.rows.first&.first ||
      self.class.uncached { self.class.unscoped.where(parent_type:, parent_id:, name:).pick(:id) }
  end
end
