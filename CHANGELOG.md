# Changelog

## 0.1.9

* Make `Counter::Value#lock!` persist missing scoped counter rows atomically before locking (using `ON CONFLICT DO NOTHING` on PostgreSQL/SQLite and `INSERT IGNORE` + locking lookup on MySQL), eliminating race conditions on `unique_counter_values` across `increment!`, `decrement!`, `recalc!`, `reset!`, `calculate!`, and `correct!`.
* Wrap `Counter::Calculated#calculate!` and `Counter::Verifyable#correct!` in `with_lock`. **Behavior change:** calling `calculate!` or `correct!` on a counter with unpersisted attribute changes now raises ActiveRecord's `"Locking a record with unpersisted changes"` error (matching `increment!`, `decrement!`, `recalc!`, and `reset!`).
* Treat calculated counters with missing dependent counters as already valid in `Counter::Verifyable#correct?` and `correct!` (previously `correct!` raised `ActiveRecord::RecordInvalid` trying to write `nil`).
* Fix `Counter::Definable#definition` memoization, keyed on `[parent_type, parent_id, name]`.
