import 'package:gql/ast.dart';

import 'package:normalize/src/utils/resolve_data_id.dart';
import 'package:normalize/src/utils/selection_plans.dart';
import 'package:normalize/src/utils/exceptions.dart';
import 'package:normalize/src/utils/deep_merge.dart';
import 'package:normalize/src/config/normalization_config.dart';
import 'package:normalize/src/policies/field_policy.dart';

/// Returns a normalized object for a given [SelectionSetNode].
///
/// This is called recursively as the AST is traversed. The recursive calls
/// share [plans], which must have been created for the same [config].
Object? normalizeNode({
  required SelectionSetNode? selectionSet,
  required Object? dataForNode,
  required Object? existingNormalizedData,
  required NormalizationConfig config,
  required void Function(String dataId, Map<String, dynamic> value) write,
  bool root = false,
  SelectionPlans? plans,
}) {
  if (dataForNode == null) return null;
  final sharedPlans = plans ?? SelectionPlans(config);

  if (dataForNode is List) {
    return dataForNode
        .map((data) => normalizeNode(
              selectionSet: selectionSet,
              dataForNode: data,
              existingNormalizedData: null,
              config: config,
              write: write,
              plans: sharedPlans,
            ))
        .toList();
  }

  // If this is a leaf node, return the data
  if (selectionSet == null) return dataForNode;

  if (dataForNode is Map) {
    final dataIdFromObject = config.dataIdFromObject;
    final dataId = resolveDataIdWithRoots(
      // A custom resolver gets a copy, so that it can't modify the caller's data
      data: dataForNode is Map<String, dynamic> && dataIdFromObject == null
          ? dataForNode
          : Map<String, dynamic>.from(dataForNode),
      typePolicies: config.typePolicies,
      dataIdFromObject: dataIdFromObject,
      rootTypenames: sharedPlans.rootTypenames,
    );

    if (dataId != null) existingNormalizedData = config.read(dataId);

    final typename = dataForNode['__typename'];

    final dataToMerge = <String, dynamic>{
      if (config.addTypename && typename != null) '__typename': typename,
    };
    for (final field in sharedPlans.fieldsFor(selectionSet, typename)) {
      final policy = field.policy;
      final mergePolicy = policy?.merge;
      final inputKey = field.resultKey;
      final storeKey = field.storeKey;
      final existingFieldData = existingNormalizedData is Map
          ? existingNormalizedData[storeKey]
          : null;

      /// If the policy can't merge or read,
      /// And the key is missing from the data,
      /// we have partial data.
      ///
      /// We have to consider reads because maybe
      /// this is a virtualized field, and thus can't be written regardless
      ///
      /// If partial data is accepted, we proceed as usual
      /// and just write nulls where data is missing
      if (!config.allowPartialData &&
          mergePolicy == null &&
          policy?.read == null &&
          !dataForNode.containsKey(inputKey)) {
        throw PartialDataException(path: [inputKey]);
      }

      try {
        final fieldData = normalizeNode(
          selectionSet: field.node.selectionSet,
          dataForNode: dataForNode[inputKey],
          existingNormalizedData: existingFieldData,
          config: config,
          write: write,
          plans: sharedPlans,
        );
        dataToMerge[storeKey] = mergePolicy == null
            ? fieldData
            : mergePolicy(
                existingFieldData,
                fieldData,
                FieldFunctionOptions(field: field.node, config: config),
              );
      } on PartialDataException catch (e) {
        throw PartialDataException(path: [inputKey, ...e.path]);
      }
    }

    // Writing the children may have changed this object, so read it again
    if (dataId != null) existingNormalizedData = config.read(dataId);

    final existing = existingNormalizedData as Map<dynamic, dynamic>?;
    final mergedData = existing == null
        ? dataToMerge
        : deepMerge(
            existing is Map<String, dynamic> ? existing : Map.from(existing),
            dataToMerge,
          );

    if (!root && dataId != null) {
      write(dataId, mergedData);
      return {config.referenceKey: dataId};
    } else {
      return mergedData;
    }
  }

  throw Exception(
    'There are sub-selections on this node, but the data is not null, an Array, or a Map',
  );
}
