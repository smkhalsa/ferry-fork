import 'package:gql/language.dart';
import 'package:normalize/normalize.dart';
import 'package:test/test.dart';

/// Selections are planned once per operation and reused for every object, so
/// these cover what must still differ between objects and between operations.
void main() {
  test('objects of different types in one list select their own fields', () {
    final document = parseString('''
      query {
        items {
          __typename
          id
          ... on Book { title }
          ... on Film { minutes }
        }
      }
    ''');
    final data = {
      '__typename': 'Query',
      'items': [
        {'__typename': 'Book', 'id': '1', 'title': 'a'},
        {'__typename': 'Film', 'id': '1', 'minutes': 90},
        {'__typename': 'Book', 'id': '2', 'title': 'b'},
      ],
    };
    final store = <String, Map<String, dynamic>?>{};

    normalizeOperation(
      read: (id) => store[id],
      write: (id, value) => store[id] = value,
      document: document,
      data: data,
    );

    expect(store['Film:1'], {'__typename': 'Film', 'id': '1', 'minutes': 90});
    expect(
      denormalizeOperation(read: (id) => store[id], document: document),
      {'items': data['items']},
    );
  });

  test('type policies apply only to their own type', () {
    final document = parseString('{ items { __typename id name } }');
    final store = <String, Map<String, dynamic>?>{
      'Query': {
        'items': [
          {r'$ref': 'A:1'},
          {r'$ref': 'B:1'},
        ],
      },
      'A:1': {'__typename': 'A', 'id': '1', 'name': 'a'},
      'B:1': {'__typename': 'B', 'id': '1', 'name': 'b'},
    };

    final result = denormalizeOperation(
      read: (id) => store[id],
      document: document,
      typePolicies: {
        'A': TypePolicy(
          fields: {'name': FieldPolicy(read: (name, _) => '$name!')},
        ),
      },
    );

    expect(result!['items'].map((item) => item['name']), ['a!', 'b']);
  });

  test('the same document can be read with different variables', () {
    final document = parseString(
      r'query($size: Int, $long: Boolean!) '
      r'{ image(size: $size) caption @include(if: $long) }',
    );
    final store = {
      'Query': {
        'image({"size":1})': 's',
        'image({"size":2})': 'm',
        'caption': 'c'
      },
    };
    Map<String, dynamic>? read(int size, bool long) => denormalizeOperation(
          read: (id) => store[id],
          document: document,
          variables: {'size': size, 'long': long},
        );

    expect(read(1, true), {'image': 's', 'caption': 'c'});
    expect(read(2, false), {'image': 'm'});
  });

  test('looks up each referenced list item once', () {
    final lookups = <String>[];
    final store = <String, Map<String, dynamic>?>{
      'Query': {
        'items': [
          {r'$ref': 'A:1'},
          {r'$ref': 'A:gone'},
        ],
      },
      'A:1': {'id': '1'},
    };

    final result = denormalizeOperation(
      read: (id) {
        lookups.add(id);
        return store[id];
      },
      document: parseString('{ items { id } }'),
    );

    expect(result, {
      'items': [
        {'id': '1'}
      ]
    });
    expect(lookups, ['Query', 'A:1', 'A:gone']);
  });
}
