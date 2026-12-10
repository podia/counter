require "test_helper"
require "minitest/mock"

class LockingTest < ActiveSupport::TestCase
  test "lock! persists and locks an unpersisted counter when the row does not exist" do
    user = User.create!
    counter = user.visits_counter
    assert counter.new_record?

    counter.with_lock do
      assert counter.persisted?
      counter.update!(value: 3)
    end

    assert_equal 3, user.visits_counter.value
  end

  test "lock! hydrates and locks the existing row using ON CONFLICT without savepoint rollbacks" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    existing = Counter::Value.create!(parent: user, name: record_name, value: 4)
    stale = Counter::Value.new(parent: user, name: record_name)

    statements = capture_sql do
      stale.with_lock do
        assert_equal existing.id, stale.id
        assert_equal 4, stale.value
        stale.update!(value: stale.value + 2)
      end
    end

    assert_equal 6, existing.reload.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
    assert_equal 1, statements.grep(/ON CONFLICT/i).size
    assert_empty statements.grep(/ROLLBACK TO SAVEPOINT/i)
  end

  test "lock! preserves a preloaded parent association without re-querying it" do
    user = User.create!
    counter = user.visits_counter

    statements = capture_sql do
      counter.with_lock do
        assert_same user, counter.parent
        assert_equal VisitsCounter.instance, counter.definition
        assert_not counter.changed?
      end
    end

    assert_empty statements.grep(/SELECT.*FROM "users"/i)
  end

  test "lock! raises ReadOnlyError when writes are prevented" do
    user = User.create!
    counter = user.visits_counter

    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) { counter.lock! }
    end
  end

  test "lock! still raises when locking a persisted counter with unsaved changes" do
    user = User.create!
    counter = Counter::Value.create!(parent: user, name: VisitsCounter.instance.record_name, value: 1)
    counter.value = 9

    assert_raises(RuntimeError) { counter.lock! }
  end

  test "lock! raises when locking a new counter with unpersisted non-identity changes" do
    user = User.create!
    counter = Counter::Value.new(parent: user, name: VisitsCounter.instance.record_name, value: 5)

    error = assert_raises(RuntimeError) { counter.lock! }
    assert_match(/unpersisted changes/, error.message)
    assert_match(/"value"/, error.message)
  end

  test "lock! works on adapters without insert conflict targets or returning (such as MySQL) using a locking lookup" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    counter = Counter::Value.new(parent: user, name: record_name)
    inserted_with_options = nil
    pick_lock_values = []

    connection = Counter::Value.connection
    connection.stub(:supports_insert_conflict_target?, false) do
      connection.stub(:supports_insert_returning?, false) do
        original_insert = Counter::Value.method(:insert)
        Counter::Value.stub(:insert, ->(attributes, **options) {
          inserted_with_options = options
          original_insert.call(attributes, **options, returning: false)
        }) do
          original_pick = ActiveRecord::Calculations.instance_method(:pick)
          ActiveRecord::Relation.define_method(:pick) do |*column_names|
            pick_lock_values << lock_value if klass == Counter::Value
            original_pick.bind_call(self, *column_names)
          end
          begin
            counter.increment!(by: 2)
          ensure
            ActiveRecord::Relation.remove_method(:pick)
          end
        end
      end
    end

    assert_equal({}, inserted_with_options)
    assert_equal [true], pick_lock_values
    assert_equal 2, user.visits_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  test "increment! preserves the existing value when initialized before a concurrent insert" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    Counter::Value.create!(parent: user, name: record_name, value: 5)
    stale = Counter::Value.new(parent: user, name: record_name)

    stale.increment!(by: 2)

    assert_equal 7, user.visits_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  test "decrement! preserves the existing value when initialized before a concurrent insert" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    Counter::Value.create!(parent: user, name: record_name, value: 5)
    stale = Counter::Value.new(parent: user, name: record_name)

    stale.decrement!(by: 2)

    assert_equal 3, user.visits_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  test "recalc! updates the existing row without duplicating when initialized before a concurrent insert" do
    user = User.create!
    record_name = ProductCounter.instance.record_name
    Counter::Value.create!(parent: user, name: record_name, value: 99)
    stale = Counter::Value.new(parent: user, name: record_name)

    stale.recalc!

    assert_equal 0, user.products_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  test "reset! resets the existing row without duplicating when initialized before a concurrent insert" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    Counter::Value.create!(parent: user, name: record_name, value: 10)
    stale = Counter::Value.new(parent: user, name: record_name)

    stale.reset!

    assert_equal 0, user.visits_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  test "calculate! does not create a row when dependent counters are missing" do
    user = User.create!

    assert_no_difference "Counter::Value.count" do
      user.conversion_rate.calculate!
    end
  end

  test "calculate! updates the existing row without duplicating when initialized before a concurrent insert" do
    user = User.create!
    user.visits_counter.increment!(by: 100)
    user.orders_counter.increment!(by: 4)
    rate_name = ConversionRateCounter.instance.record_name
    Counter::Value.where(parent: user, name: rate_name).update_all(value: 0)

    stale = Counter::Value.new(parent: user, name: rate_name)
    stale.calculate!

    assert_equal 4, user.conversion_rate.value
    assert_equal 1, Counter::Value.where(parent: user, name: rate_name).count
  end

  test "correct! does not create a row for an unpersisted counter that is already accurate" do
    user = User.create!

    assert_no_difference "Counter::Value.count" do
      assert_equal true, user.products_counter.correct!
    end
  end

  test "correct? and correct! agree and do not create a row when a calculated counter is missing dependent counters" do
    user = User.create!

    assert_no_difference "Counter::Value.count" do
      assert_equal true, user.conversion_rate.correct?
      assert_equal true, user.conversion_rate.correct!
    end
  end

  test "correct? and correct! agree and do not raise when a persisted calculated counter is missing dependent counters" do
    user = User.create!
    rate = Counter::Value.create!(parent: user, name: ConversionRateCounter.instance.record_name, value: 12)

    assert_equal true, rate.correct?
    assert_equal true, rate.correct!
    assert_equal 12, rate.reload.value
  end

  test "correct! heals an existing drifted row when initialized before a concurrent insert" do
    user = User.create!
    record_name = ProductCounter.instance.record_name
    Counter::Value.create!(parent: user, name: record_name, value: 7)
    stale = Counter::Value.new(parent: user, name: record_name)

    assert_equal false, stale.correct!
    assert_equal 0, user.products_counter.value
    assert_equal 1, Counter::Value.where(parent: user, name: record_name).count
  end

  private

  def capture_sql
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      statements << payload[:sql]
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end

class LockingConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "serializes concurrent increment! calls on an unpersisted counter without losing updates or savepoints" do
    user = User.create!
    record_name = VisitsCounter.instance.record_name
    statements = []
    mutex = Mutex.new
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      mutex.synchronize { statements << payload[:sql] }
    end

    run_concurrently(4) do
      Counter::Value.new(parent_type: "User", parent_id: user.id, name: record_name).increment!(by: 3)
    end

    counters = Counter::Value.where(parent: user, name: record_name)
    assert_equal 1, counters.count
    assert_equal 12, counters.sole.value
    assert_empty statements.grep(/\bSAVEPOINT\b/i)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    Counter::Value.where(parent: user).delete_all if user
    user&.delete
  end

  test "serializes concurrent recalc! calls on an unpersisted counter without unique violations" do
    user = User.create!

    run_concurrently(3) do
      User.find(user.id).products_counter.recalc!
    end

    counters = Counter::Value.where(parent: user, name: ProductCounter.instance.record_name)
    assert_equal 1, counters.count
    assert_equal 0, counters.sole.value
  ensure
    Counter::Value.where(parent: user).delete_all if user
    user&.delete
  end

  test "serializes concurrent calculate! calls on an unpersisted calculated counter" do
    user = User.create!
    Counter::Value.insert_all!([
      {parent_type: "User", parent_id: user.id, name: VisitsCounter.instance.record_name, value: 100},
      {parent_type: "User", parent_id: user.id, name: OrdersCounter.instance.record_name, value: 5}
    ])

    rate_name = ConversionRateCounter.instance.record_name
    assert_not Counter::Value.where(parent: user, name: rate_name).exists?

    run_concurrently(3) do
      User.find(user.id).conversion_rate.calculate!
    end

    counters = Counter::Value.where(parent: user, name: rate_name)
    assert_equal 1, counters.count
    assert_equal 5, counters.sole.value
  ensure
    Counter::Value.where(parent: user).delete_all if user
    user&.delete
  end

  private

  def run_concurrently(count)
    ready = Queue.new
    start = Queue.new

    threads = count.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          yield
        end
      rescue => error
        error
      end
    end

    count.times { ready.pop(timeout: 10) }
    count.times { start << true }

    results = threads.map(&:value)
    results.each { |result| raise result if result.is_a?(Exception) }
  ensure
    count.times { start&.push(true) }
    threads&.each(&:join)
  end
end
