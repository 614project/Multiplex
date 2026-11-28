import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../api/comfy_workflow.dart';
import '../core/ids.dart';
import '../models/img2img.dart';
import 'file_io.dart';

/// Inpainting masks: grayscale PNGs the size of their source image, white where the image is
/// repainted. They live next to the source images, so pruning, cloning and exports treat them alike.
abstract final class InpaintMasks {
  static const filePrefix = 'mask-';

  static bool isMaskFile(String path) => p.basename(path).startsWith(filePrefix);

  /// Stores [png] in [folder] under a new name and returns the new file's path.
  static Future<String> store(String folder, Uint8List png) async {
    if (img.PngDecoder().startDecode(png) == null) {
      throw const FormatException('The mask is not a PNG image.');
    }

    final path = p.join(folder, '$filePrefix${newId().substring(0, 12)}.png');
    await FileIo.writeBytesAtomic(path, png);
    return path;
  }

  /// Whether [png] marks any pixel for repainting.
  static bool hasMaskedPixels(Uint8List png) {
    final image = img.decodePng(png);
    if (image == null) {
      return false;
    }

    for (final pixel in image) {
      if (pixel.luminanceNormalized * pixel.aNormalized > 0.02) {
        return true;
      }
    }

    return false;
  }

  /// Fits [mask] to [width] × [height] the way [resizeMode] fits the source image, blurs it by
  /// [blur] pixels and returns it as a black and white PNG. ComfyUI gets masks prepared like this, since
  /// its core nodes neither resize masks along with the image nor blur them like WebUI does.
  /// Borders that "Resize and fill" adds are part of the mask, so they are painted too.
  static Uint8List fitForComfy(
    Uint8List mask, {
    required int width,
    required int height,
    required String resizeMode,
    required int blur,
  }) {
    final decoded = img.decodeImage(mask);
    if (decoded == null) {
      throw const FormatException('The inpainting mask could not be read.');
    }

    final gray = img.Image(width: decoded.width, height: decoded.height);
    for (final pixel in decoded) {
      final value = (pixel.luminanceNormalized * pixel.aNormalized * 255).round();
      gray.setPixelRgb(pixel.x, pixel.y, value, value, value);
    }

    img.Image fitted;
    switch (Img2ImgResizeModes.normalize(resizeMode)) {
      case Img2ImgResizeModes.cropAndResize:
        final scale = width / gray.width > height / gray.height ? width / gray.width : height / gray.height;
        final scaledWidth = (gray.width * scale).round().clamp(width, 1 << 16);
        final scaledHeight = (gray.height * scale).round().clamp(height, 1 << 16);
        final scaled = img.copyResize(gray, width: scaledWidth, height: scaledHeight);
        fitted = img.copyCrop(
          scaled,
          x: (scaledWidth - width) ~/ 2,
          y: (scaledHeight - height) ~/ 2,
          width: width,
          height: height,
        );
      case Img2ImgResizeModes.resizeAndFill:
        final fit = ComfyWorkflow.fitInside(gray.width, gray.height, width, height);
        final scaled = img.copyResize(gray, width: fit.width, height: fit.height);
        fitted = img.Image(width: width, height: height);
        img.fill(fitted, color: img.ColorUint8.rgb(255, 255, 255));
        img.compositeImage(fitted, scaled, dstX: (width - fit.width) ~/ 2, dstY: (height - fit.height) ~/ 2);
      default:
        fitted = img.copyResize(gray, width: width, height: height);
    }

    if (blur > 0) {
      fitted = img.gaussianBlur(fitted, radius: blur.clamp(1, InpaintDefaults.maxMaskBlur));
    }

    return img.encodePng(fitted);
  }
}
