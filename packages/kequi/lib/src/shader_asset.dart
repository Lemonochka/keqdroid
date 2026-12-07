import 'dart:ui' as ui;

// В приложении ассеты пакета лежат под packages/kequi/, а в тестах самого пакета без префикса
Future<ui.FragmentProgram> loadKequiShader(String path) async {
  try {
    return await ui.FragmentProgram.fromAsset('packages/kequi/$path');
  } on Object {
    return ui.FragmentProgram.fromAsset(path);
  }
}
