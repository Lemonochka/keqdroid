import 'dart:io';

import 'package:flutter/painting.dart';

abstract final class KequiCoverImage {
  static const int maxCoverDimension = 1280;

  static ImageProvider file(
    String path, {
    int maxDimension = maxCoverDimension,
  }) => ResizeImage(
    FileImage(File(path)),
    width: maxDimension,
    height: maxDimension,
    policy: ResizeImagePolicy.fit,
  );
}
