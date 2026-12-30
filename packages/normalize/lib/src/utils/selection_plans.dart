import 'package:gql/ast.dart';
import 'package:normalize/src/config/normalization_config.dart';
import 'package:normalize/src/policies/field_policy.dart';
import 'package:normalize/src/utils/expand_fragments.dart';
import 'package:normalize/src/utils/field_key.dart';
import 'package:normalize/src/utils/resolve_root_typename.dart';

/// Remembers how each selection set applies to each type, so that the work is
/// done once per operation rather than once per object.
///
/// The fields selected on an object, and their keys in the store, depend only
/// on the selection set, the object's type and the [NormalizationConfig]. An
/// instance must therefore not outlive the operation its config was made for.
class SelectionPlans {
  final NormalizationConfig _config;

  // Compares by identity, since AST nodes compare by deep equality.
  final Map<SelectionSetNode, Map<String?, List<PlannedField>>> _plans =
      Map.identity();

  /// The type names of the root operations, given the config's type policies.
  late final Set<String> rootTypenames = allRootTypenames(_config.typePolicies);

  SelectionPlans(this._config);

  /// The fields that [selectionSet] selects on an object of type [typename].
  List<PlannedField> fieldsFor(
    SelectionSetNode selectionSet,
    String? typename,
  ) {
    final plansForType = _plans[selectionSet] ??= {};
    return plansForType[typename] ??= _plan(selectionSet, typename);
  }

  List<PlannedField> _plan(SelectionSetNode selectionSet, String? typename) {
    final fieldPolicies = _config.typePolicies[typename]?.fields;
    return [
      for (final node in expandFragments(
        typename: typename,
        selectionSet: selectionSet,
        fragmentMap: _config.fragmentMap,
        possibleTypes: _config.possibleTypes,
        variables: _config.variables,
      ))
        PlannedField(
          node,
          fieldPolicies?[node.name.value],
          _config.variables,
        ),
    ];
  }
}

/// A selected field, with everything about it that is the same for every
/// object of a type.
class PlannedField {
  final FieldNode node;
  final FieldPolicy? policy;

  /// The key of this field in the operation's result.
  final String resultKey;

  /// The key of this field in the store.
  ///
  /// Computed on first use, because encoding the arguments can throw and must
  /// only do so if the field is reached.
  late final String storeKey = FieldKey(node, _variables, policy).toString();

  final Map<String, dynamic> _variables;

  PlannedField(this.node, this.policy, this._variables)
      : resultKey = node.alias?.value ?? node.name.value;
}
