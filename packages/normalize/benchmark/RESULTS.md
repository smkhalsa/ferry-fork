# normalize read and write performance

Measured December 30, 2026, against ferry `88136da2`.

| Scenario | Before | After | Change |
|---|---:|---:|---:|
| Read feed, 1,000 posts | 31.9 ms | 5.6 ms | **82% less (5.7×)** |
| Read feed, 100 posts | 2.30 ms | 0.44 ms | 81% less (5.3×) |
| Read plain list, 1,000 posts | 1.83 ms | 0.54 ms | 71% less (3.4×) |
| Write feed, 1,000 posts | 53.9 ms | 12.0 ms | 78% less (4.5×) |
| Update one post, 100 cached | 8.3 µs | 7.6 µs | within noise |
| Update one post, 1,000 cached | 9.7 µs | 6.8 µs | within noise |
| Update one post, 10,000 cached | 7.9 µs | 8.6 µs | within noise |

The cost of updating one post does not grow with the cache. That was already
true before this change.

## Method

- Ahead-of-time compiled, Dart 3.13.2, macOS 26.6.2, Intel Core i7-9750H.
- Each figure is the median of six runs' medians. Runs of the two builds
  alternated, to spread thermal drift evenly.
- 1,000-post feed read, range over the six runs: 27.9 to 33.9 ms before, 4.7 to
  5.9 ms after. An earlier set of six runs also showed an 82% cut.
- The feed query uses nested fragments, arguments and an `@include`. The plain
  list has none of these, so it shows the gain without fragments.
- The data is synthetic, and the store is an in-memory map. This measures
  normalize alone, not Ferry, JSON parsing or widget builds, and was not run on
  a phone.

## What was slow

CPU profile of the original code, share of time including callees:

| Function | Read | Write |
|---|---:|---:|
| `expandFragments` | 43% | 25% |
| `FieldKey` (constructor and `toString`) | about 20% | not in the top entries |
| `resolveDataId` | not called per object | 10.5% |

## What changed

- `SelectionPlans` works out the fields for each selection set and type once per
  operation, instead of once per object. It also keeps each field's store key.
- The set of root type names is built once per operation.
- Objects are no longer copied where they are only read, and each reference in
  a list is looked up once instead of twice.

The public API is unchanged.

## Checks

- Tests pass for normalize (169, four of them new), ferry_cache (48) and
  ferry (90).
- 100,000 random queries, each written and read twice with random policies,
  missing data and evicted objects, gave the same results, errors, store writes
  and set of ids read as the original code. The fuzzer is not in this repository.

One difference: a policy function that modifies the `variables` map during an
operation may no longer affect fields already planned.

## Reproduce

```sh
dart compile exe benchmark/normalize_benchmark.dart -o /tmp/normalize_benchmark
/tmp/normalize_benchmark
```

To compare, run the same file against the `lib` of the commit above. Matching
digests mean matching output.
