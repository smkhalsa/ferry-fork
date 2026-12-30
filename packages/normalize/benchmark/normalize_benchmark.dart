// Measures cache writes, reads and single-record updates.
//
// Compile ahead of time, as Flutter release builds are:
//
//   dart compile exe benchmark/normalize_benchmark.dart -o /tmp/bench
//   /tmp/bench [--json] [--quick]
//
// Every scenario prints a digest of its output, so two builds can be checked
// for identical results as well as compared for speed.
import 'dart:convert';
import 'dart:io';

import 'package:gql/language.dart';
import 'package:normalize/normalize.dart';

typedef Json = Map<String, dynamic>;
typedef Store = Map<String, Map<String, dynamic>?>;

final feedQuery = parseString(r'''
query Feed($first: Int!, $avatarSize: Int!, $withStats: Boolean!) {
  feed(first: $first, orderBy: {field: CREATED_AT, direction: DESC}) {
    ...PostCard
  }
}

fragment PostCard on Post {
  id
  title
  body
  createdAt
  tags
  author { ...UserChip }
  stats @include(if: $withStats) { likes views }
  comments(first: 3) {
    id
    text
    author { ...UserChip }
  }
  ... on Post { author { id handle } }
}

fragment UserChip on User {
  id
  name
  avatarUrl(size: $avatarSize)
}
''');

/// No fragments, arguments or directives: the least work per field.
final plainQuery = parseString('{ feed { id title body createdAt } }');

final postFragment = parseString(r'''
fragment PostUpdate on Post { id title stats { likes views } }
''');

Json variablesFor(int posts) =>
    {'first': posts, 'avatarSize': 64, 'withStats': true};

/// A feed of [posts] posts by 100 authors, with three comments on each post.
Json feedData(int posts) {
  Json user(int i) => {
        '__typename': 'User',
        'id': 'u${i % 100}',
        'name': 'User ${i % 100}',
        'avatarUrl': 'https://example.com/u/${i % 100}.png',
      };
  return {
    '__typename': 'Query',
    'feed': [
      for (var i = 0; i < posts; i++)
        {
          '__typename': 'Post',
          'id': 'p$i',
          'title': 'Post $i',
          'body': 'Body of post $i',
          'createdAt': '2026-01-01T00:00:00Z',
          'tags': ['a', 'b'],
          'author': {...user(i), 'handle': '@user${i % 100}'},
          'stats': {'__typename': 'Stats', 'likes': i, 'views': i * 10},
          'comments': [
            for (var c = 0; c < 3; c++)
              {
                '__typename': 'Comment',
                'id': 'c$i-$c',
                'text': 'Comment $c on post $i',
                'author': user(i * 3 + c),
              }
          ],
        }
    ],
  };
}

void writeFeed(Store store, Json data, int posts) => normalizeOperation(
      read: (id) => store[id],
      write: (id, value) => store[id] = value,
      document: feedQuery,
      variables: variablesFor(posts),
      data: data,
      addTypename: true,
    );

Json? readFeed(Store store, int posts) => denormalizeOperation(
      read: (id) => store[id],
      document: feedQuery,
      variables: variablesFor(posts),
      addTypename: true,
    );

void updatePost(Store store, int likes) => normalizeFragment(
      read: (id) => store[id],
      write: (id, value) => store[id] = value,
      document: postFragment,
      idFields: const {'id': 'p7'},
      data: {
        '__typename': 'Post',
        'id': 'p7',
        'title': 'Edited',
        'stats': {'__typename': 'Stats', 'likes': likes, 'views': 1},
      },
      addTypename: true,
    );

/// FNV-1a over the encoded value; stable across runs and builds.
String digest(Object? value) {
  var hash = 0x811c9dc5;
  for (final unit in utf8.encode(json.encode(value))) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// Times [body], batching calls so that one sample takes at least 2 ms.
Json measure(String name, void Function() body, Duration budget) {
  final warmup = Stopwatch()..start();
  var calls = 0;
  while (warmup.elapsed < budget ~/ 4 || calls < 3) {
    body();
    calls++;
  }
  final perCall = warmup.elapsedMicroseconds / calls;
  final batch = perCall >= 2000 ? 1 : (2000 / perCall).ceil();

  final samples = <double>[];
  final total = Stopwatch()..start();
  final watch = Stopwatch();
  while (total.elapsed < budget || samples.length < 15) {
    watch
      ..reset()
      ..start();
    for (var i = 0; i < batch; i++) {
      body();
    }
    watch.stop();
    samples.add(watch.elapsedMicroseconds / batch);
  }
  samples.sort();
  return {
    'name': name,
    'medianUs': samples[samples.length ~/ 2],
    'p90Us': samples[(samples.length * 0.9).floor()],
    'minUs': samples.first,
    'samples': samples.length,
  };
}

void main(List<String> args) {
  final budget = Duration(milliseconds: args.contains('--quick') ? 400 : 2000);
  final results = <Json>[];

  void run(String name, void Function() body, Object? Function() output) {
    results.add(measure(name, body, budget)..['digest'] = digest(output()));
  }

  final data = feedData(1000);
  run('write feed, 1000 posts', () => writeFeed({}, data, 1000), () {
    final store = Store();
    writeFeed(store, data, 1000);
    return store;
  });

  for (final posts in [100, 1000]) {
    final store = Store();
    writeFeed(store, feedData(posts), posts);
    run('read feed, $posts posts', () => readFeed(store, posts),
        () => readFeed(store, posts));
  }

  final plainStore = Store();
  final plainData = {
    '__typename': 'Query',
    'feed': [
      for (var i = 0; i < 1000; i++)
        {
          '__typename': 'Post',
          'id': 'p$i',
          'title': 'Post $i',
          'body': 'Body of post $i',
          'createdAt': '2026-01-01T00:00:00Z',
        }
    ],
  };
  normalizeOperation(
    read: (id) => plainStore[id],
    write: (id, value) => plainStore[id] = value,
    document: plainQuery,
    data: plainData,
    addTypename: true,
  );
  Json? readPlain() => denormalizeOperation(
        read: (id) => plainStore[id],
        document: plainQuery,
        addTypename: true,
      );
  run('read plain list, 1000 posts', readPlain, readPlain);

  // The cost of one update should not depend on how much is cached.
  for (final posts in [100, 1000, 10000]) {
    final store = Store();
    writeFeed(store, feedData(posts), posts);
    var likes = 0;
    run('update one post, $posts cached', () => updatePost(store, likes++), () {
      updatePost(store, 42);
      return store['Post:p7'];
    });
  }

  if (args.contains('--json')) {
    print(json.encode(results));
    return;
  }
  stdout.writeln('${'scenario'.padRight(34)}${'median'.padLeft(12)}'
      '${'p90'.padLeft(12)}  digest');
  for (final r in results) {
    String us(String key) => '${(r[key] as double).toStringAsFixed(1)} us';
    stdout.writeln('${(r['name'] as String).padRight(34)}'
        '${us('medianUs').padLeft(12)}${us('p90Us').padLeft(12)}'
        '  ${r['digest']}');
  }
}
