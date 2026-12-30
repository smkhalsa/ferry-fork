import 'package:gql/ast.dart';
import 'package:normalize/src/config/normalization_config.dart';
import 'package:normalize/src/policies/field_policy.dart';
import 'package:normalize/src/utils/exceptions.dart';
import 'package:normalize/src/utils/selection_plans.dart';
import 'package:normalize/src/utils/well_known_directives.dart';

/// Returns a denormalized object for a given [SelectionSetNode].
///
/// This is called recursively as the AST is traversed. The recursive calls
/// share [plans], which must have been created for the same [config].
Object? denormalizeNode({
  required SelectionSetNode? selectionSet,
  required Object? dataForNode,
  required NormalizationConfig config,
  SelectionPlans? plans,
}) {
  if (dataForNode == null) return null;
  plans ??= SelectionPlans(config);

  if (dataForNode is List) {
    final newList = <Object?>[];
    for (final item in dataForNode) {
      Map<String, dynamic>? referenceData;
      if (item is Map && item.containsKey(config.referenceKey)) {
        referenceData = config.read(item[config.referenceKey]);
        // Leave out references to objects that don't exist.
        if (referenceData == null) continue;
      }
      try {
        newList.add(
          referenceData != null && selectionSet != null
              ? _denormalizeObject(selectionSet, referenceData, config, plans)
              : denormalizeNode(
                  selectionSet: selectionSet,
                  dataForNode: item,
                  config: config,
                  plans: plans,
                ),
        );
      } on DanglingReferenceException {
        // Ignore the list items with partial data.
        if (!config.allowDanglingReference) rethrow;
      }
    }
    return newList;
  }

  // If this is a leaf node, return the data
  if (selectionSet == null) return dataForNode;

  if (dataForNode is Map) {
    final Map<String, dynamic> data;
    if (dataForNode.containsKey(config.referenceKey)) {
      final referenceData = config.read(dataForNode[config.referenceKey]);
      if (referenceData == null) {
        throw const DanglingReferenceException(path: []);
      }
      data = referenceData;
    } else {
      data = dataForNode is Map<String, dynamic>
          ? dataForNode
          : Map<String, dynamic>.from(dataForNode);
    }
    return _denormalizeObject(selectionSet, data, config, plans);
  }

  throw Exception(
    'There are sub-selections on this node, but the data is not null, an Array, or a Map',
  );
}

/// Denormalizes [data], an object whose reference has been resolved.
Map<String, dynamic>? _denormalizeObject(
  SelectionSetNode selectionSet,
  Map<String, dynamic> data,
  NormalizationConfig config,
  SelectionPlans plans,
) {
  final result = <String, dynamic>{};

  for (final field in plans.fieldsFor(selectionSet, data['__typename'])) {
    final fieldNode = field.node;
    final readPolicy = field.policy?.read;
    final storeKey = field.storeKey;
    final fieldData = data[storeKey];

    /// If the policy can't read,
    /// and the key is missing from the data,
    /// we have partial data
    if (readPolicy == null &&
        fieldData == null &&
        !data.containsKey(storeKey)) {
      if (config.allowPartialData || isSkipped(fieldNode, config.variables)) {
        continue;
      }
      throw PartialDataException(path: [field.resultKey]);
    }

    try {
      // we can denormalize missing fields with policies
      // because they may be purely virtualized
      result[field.resultKey] = readPolicy != null
          ? readPolicy(
              fieldData,
              FieldFunctionOptions(field: fieldNode, config: config),
            )
          : denormalizeNode(
              selectionSet: fieldNode.selectionSet,
              dataForNode: fieldData,
              config: config,
              plans: plans,
            );
    } on PartialDataException catch (e) {
      throw e.copyWith(fieldName: storeKey);
    }
  }

  return result.isEmpty ? null : result;
}
