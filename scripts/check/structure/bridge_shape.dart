import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

bool isPublic(String name) => !name.startsWith('_');

String signature(Iterable<String?> parts) => parts.nonNulls.join(' ');

Iterable<String> members(Iterable<ClassMember> declarations) sync* {
  for (final declaration in declarations) {
    switch (declaration) {
      case FieldDeclaration(:final fields, :final isStatic):
        for (final field in fields.variables) {
          if (!isPublic(field.name.lexeme)) continue;
          yield signature([
            if (isStatic) 'static',
            fields.keyword?.lexeme,
            fields.type?.toSource(),
            field.name.lexeme,
          ]);
        }
      case ConstructorDeclaration(:final name)
          when name == null || isPublic(name.lexeme):
        yield signature([
          declaration.constKeyword?.lexeme,
          declaration.factoryKeyword?.lexeme,
          name?.lexeme ?? 'new',
          declaration.parameters.toSource(),
        ]);
      case MethodDeclaration(:final name)
          when isPublic(name.lexeme) &&
              name.lexeme != 'hashCode' &&
              !declaration.isOperator:
        yield signature([
          if (declaration.isStatic) 'static',
          declaration.returnType?.toSource(),
          declaration.propertyKeyword?.lexeme,
          name.lexeme,
          declaration.typeParameters?.toSource(),
          declaration.parameters?.toSource(),
        ]);
      default:
        break;
    }
  }
}

Map<String, List<String>> shape(String source) {
  final parsed = parseString(content: source);
  final result = <String, List<String>>{};
  for (final declaration in parsed.unit.declarations) {
    switch (declaration) {
      case ClassDeclaration(:final namePart)
          when isPublic(namePart.typeName.lexeme):
        result[signature([
          declaration.abstractKeyword?.lexeme,
          declaration.sealedKeyword?.lexeme,
          'class',
          namePart.toSource(),
          declaration.extendsClause?.toSource(),
          declaration.withClause?.toSource(),
          declaration.implementsClause?.toSource(),
        ])] = members(
          declaration.body.childEntities.whereType<ClassMember>(),
        ).toList()..sort();
      case EnumDeclaration(
            :final namePart,
            body: BlockEnumBody(:final constants),
          )
          when isPublic(namePart.typeName.lexeme):
        result['enum ${namePart.toSource()}'] = [
          for (final value in constants) value.name.lexeme,
          ...members(declaration.body.childEntities.whereType<ClassMember>()),
        ];
      case FunctionDeclaration(:final name, :final functionExpression)
          when isPublic(name.lexeme):
        result[signature([
              declaration.returnType?.toSource(),
              declaration.propertyKeyword?.lexeme,
              name.lexeme,
              functionExpression.typeParameters?.toSource(),
              functionExpression.parameters?.toSource(),
            ])] =
            [];
    }
  }
  return result;
}

Future<void> main() async {
  final files = (jsonDecode(await stdin.transform(utf8.decoder).join()) as Map)
      .cast<String, String>();
  print(
    jsonEncode({
      for (final MapEntry(key: file, value: source) in files.entries)
        file: shape(source),
    }),
  );
}
