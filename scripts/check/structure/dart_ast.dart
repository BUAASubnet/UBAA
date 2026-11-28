import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/source/line_info.dart';

const frozenConstructors = {
  'UbaaMainShell',
  'FeatureDetailView',
  'FeatureDetailList',
  'UbaaAppHost',
  'AgendaView',
};

String scoped(String owner, String name) =>
    owner.isEmpty ? name : '$owner.$name';

String? ownerName(AstNode node) => switch (node) {
  ClassDeclaration() => node.namePart.typeName.lexeme,
  EnumDeclaration() => node.namePart.typeName.lexeme,
  MixinDeclaration() => node.name.lexeme,
  ExtensionTypeDeclaration() => node.namePart.typeName.lexeme,
  ExtensionDeclaration() =>
    node.name?.lexeme ??
        '<extension:${node.onClause?.extendedType.toSource()}>',
  VariableDeclaration() => node.name.lexeme,
  _ => null,
};

bool hasWildcard(
  DartPattern pattern,
  DartType type,
  ResolvedUnitResult result,
) => switch (pattern) {
  WildcardPattern(type: final annotation) =>
    annotation == null ||
        result.typeSystem.isSubtypeOf(
          result.typeSystem.promoteToNonNull(type),
          annotation.type!,
        ),
  NullCheckPattern() => hasWildcard(pattern.pattern, type, result),
  ParenthesizedPattern() => hasWildcard(pattern.pattern, type, result),
  LogicalOrPattern() =>
    hasWildcard(pattern.leftOperand, type, result) ||
        hasWildcard(pattern.rightOperand, type, result),
  _ => false,
};

class UnitCheck {
  UnitCheck(this.result, this.label, this.owned, this.metrics);

  final ResolvedUnitResult result;
  final String label;
  final Set<String> owned;
  final Map<String, Map<String, int>> metrics;
  final names = <String, int>{};
  final dispatches = <String, int>{};

  String qualified(String owner, String name) {
    final key = scoped(owner, name);
    final number = names.update(key, (value) => value + 1, ifAbsent: () => 1);
    return number == 1 ? key : '$key#$number';
  }

  int line(int offset) => result.lineInfo.getLocation(offset).lineNumber;
  int length(AstNode node) => line(node.end - 1) - line(node.offset) + 1;

  LineInfo get lines => result.lineInfo;

  void add(String rule, String key, int value, {bool count = false}) {
    final values = metrics[rule]!;
    final identity = '$label:$key';
    values.update(
      identity,
      (prior) => count ? prior + value : value,
      ifAbsent: () => value,
    );
  }

  void callable(
    AstNode node,
    String name,
    FormalParameterList? formals, {
    String? constructorOwner,
    int? lineCount,
  }) {
    final measured = lineCount ?? length(node);
    if (measured > 100) add('A3', name, measured);
    final parameters = formals?.parameters;
    if (parameters == null) return;
    if (constructorOwner == null) {
      if (parameters.length > 7) add('B1', name, parameters.length);
    } else {
      if (parameters.length > 15) add('B2', name, parameters.length);
      if (frozenConstructors.contains(constructorOwner)) {
        for (final parameter in parameters) {
          if (parameter.name case final name?) {
            add('B2-params', '$constructorOwner:${name.lexeme}', 1);
          }
        }
      }
    }
  }

  bool openSet(AstNode arm) {
    final lineNumber = line(arm.offset);
    if (lineNumber < 2) return false;
    final before = result.content.substring(
      lines.getOffsetOfLine(lineNumber - 2),
      lines.getOffsetOfLine(lineNumber - 1),
    );
    return RegExp(r'^\s*// structure: open-set[ \t]+\S.*$')
        .hasMatch(before.trimRight());
  }

  void dispatch(Expression subject, Iterable<AstNode> arms, String owner) {
    final number = dispatches.update(
      owner,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    final type = subject.staticType;
    if (type is! InterfaceType) return;
    final element = type.element;
    if (element is! EnumElement &&
        !(element is ClassElement && element.isSealed)) {
      return;
    }
    final source = element.firstFragment.libraryFragment.source.fullName;
    if (!owned.contains(source)) return;
    for (final arm in arms) {
      final pattern = switch (arm) {
        SwitchExpressionCase() => arm.guardedPattern,
        SwitchPatternCase() => arm.guardedPattern,
        _ => null,
      };
      final fallback =
          arm is SwitchDefault ||
          (pattern != null &&
              pattern.whenClause == null &&
              hasWildcard(pattern.pattern, type, result));
      if (fallback && !openSet(arm)) {
        add(
          'C1-Dart-dispatch',
          '$owner:switch#$number:${element.name}',
          1,
          count: true,
        );
      }
    }
  }

  void visit(AstNode node, String owner) {
    switch (node) {
      case FunctionDeclaration():
        owner = qualified(owner, node.name.lexeme + (node.isSetter ? '=' : ''));
        callable(node, owner, node.functionExpression.parameters);
      case MethodDeclaration():
        owner = qualified(owner, node.name.lexeme + (node.isSetter ? '=' : ''));
        callable(node, owner, node.parameters);
      case ConstructorDeclaration():
        final className = owner.split('.').last;
        owner = scoped(owner, node.name?.lexeme ?? '<new>');
        callable(node, owner, node.parameters, constructorOwner: className);
      case PrimaryConstructorDeclaration():
        final className = owner.split('.').last;
        owner = scoped(owner, node.constructorName?.name.lexeme ?? '<new>');
        final body = node.body;
        final physicalLines = body == null
            ? null
            : length(node) +
                  length(body) -
                  (line(node.end - 1) == line(body.offset) ? 1 : 0);
        callable(
          node,
          owner,
          node.formalParameters,
          constructorOwner: className,
          lineCount: physicalLines,
        );
      case FunctionExpression() when node.parent is! FunctionDeclaration:
        owner = qualified(owner, '<closure>');
        callable(node, owner, node.parameters);
      case SwitchExpression():
        dispatch(node.expression, node.cases, owner);
      case SwitchStatement():
        dispatch(node.expression, node.members, owner);
      default:
        if (ownerName(node) case final name?) owner = scoped(owner, name);
    }
    for (final child in node.childEntities.whereType<AstNode>()) {
      visit(child, owner);
    }
  }
}

Future<void> main(List<String> arguments) async {
  final input = jsonDecode(File(arguments.single).readAsStringSync()) as Map;
  final root = input['root'] as String;
  final targets = (input['targets'] as Map).cast<String, String>();
  final owned = (input['owned'] as List).cast<String>().toSet();
  final metrics = {
    for (final rule in ['A3', 'B1', 'B2', 'B2-params', 'C1-Dart-dispatch'])
      rule: <String, int>{},
  };

  final contexts = AnalysisContextCollection(includedPaths: [root]);
  try {
    for (final MapEntry(key: path, value: label) in targets.entries) {
      final result = await contexts
          .contextFor(path)
          .currentSession
          .getResolvedUnit(path);
      if (result is! ResolvedUnitResult) {
        throw StateError('无法解析 $label：${result.runtimeType}');
      }
      for (final diagnostic in result.diagnostics) {
        if (diagnostic.diagnosticCode.type.name == 'SYNTACTIC_ERROR') {
          throw StateError('$label：${diagnostic.diagnosticCode.name}');
        }
      }
      UnitCheck(result, label, owned, metrics).visit(result.unit, '');
    }
    print(jsonEncode(metrics));
  } finally {
    await contexts.dispose();
  }
}
