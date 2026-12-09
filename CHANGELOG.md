# Changelog

## 0.1.9

* Make `Counter::Value#lock!` persist missing scoped counter rows atomically before locking (using `ON CONFLICT DO NOTHING` on PostgreSQL/SQLite, `INSERT IGNORE` on MySQL, and a `RecordNotUnique` fallback otherwise), eliminating race conditions on `unique_counter_values` across `increment!`, `decrement!`, `recalc!`, `reset!`, `calculate!`, and `correct!`.
* Wrap `Counter::Calculated#calculate!` and `Counter::Verifyable#correct!` in `with_lock`. **Behavior change:** calling `calculate!` or `correct!` on a counter with unpersisted attribute changes now raises ActiveRecord's `"Locking a record with unpersisted changes"` error (matching `increment!`, `decrement!`, `recalc!`, and `reset!`).
* Skip updating in `Counter::Verifyable#correct!` when a calculated counter is missing dependent counters (previously raised `ActiveRecord::RecordInvalid` trying to write `nil`).
* Fix `Counter::Definable#definition` memoization (invalidating on `reload` or identity attribute changes).
