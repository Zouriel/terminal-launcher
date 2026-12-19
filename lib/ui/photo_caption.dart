import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

/// What the camera button by the home bar's mic offers.
enum PhotoSource { camera, gallery }

/// The camera button's choice: take a photo or choose one from the gallery.
/// Null when closed.
Future<PhotoSource?> showPhotoSourceMenu(BuildContext context) =>
    showUiActionSheet<PhotoSource>(
      context: context,
      title: 'Photo for the agent',
      actions: const [
        UiActionSheetAction(
          label: 'Take photo',
          value: PhotoSource.camera,
          icon: HugeIcons.strokeRoundedCamera01,
        ),
        UiActionSheetAction(
          label: 'Choose from gallery',
          value: PhotoSource.gallery,
          icon: HugeIcons.strokeRoundedImage01,
        ),
      ],
      cancelLabel: '',
    );

/// The caption step for a photo picked from the gallery: the picture
/// ([imagePath], a file the app can read; null shows no preview) and an
/// "Add a caption" field. The caption once sent ('' for just the photo), or
/// null when cancelled.
Future<String?> showPhotoCaption(BuildContext context, {String? imagePath}) =>
    showUiModal<String>(
      context: context,
      title: 'Photo for the agent',
      size: UiModalSize.sm,
      closeOnBackdrop: false,
      builder: (_) => PhotoCaption(imagePath: imagePath),
    );

class PhotoCaption extends StatefulWidget {
  const PhotoCaption({super.key, this.imagePath});

  final String? imagePath;

  @override
  State<PhotoCaption> createState() => _PhotoCaptionState();
}

class _PhotoCaptionState extends State<PhotoCaption> {
  final _caption = TextEditingController();

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  void _send() => Navigator.of(context).pop(_caption.text.trim());

  @override
  Widget build(BuildContext context) {
    final ui = context.ui;
    final gap = SizedBox(height: ui.space3);
    final path = widget.imagePath;
    final width =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .round();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (path != null) ...[
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .4,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(ui.radiusLg),
              child: Image.file(
                File(path),
                key: const ValueKey('photo-caption-image'),
                fit: BoxFit.contain,
                cacheWidth: width,
                semanticLabel: 'The photo for the agent',
                errorBuilder: (context, _, _) => UiText(
                  'Preview unavailable',
                  tone: UiTextTone.muted,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
          gap,
        ],
        UiInput(
          key: const ValueKey('photo-caption-input'),
          controller: _caption,
          autofocus: true,
          semanticLabel: 'Caption',
          placeholder: 'Add a caption',
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.send,
          inputFormatters: [LengthLimitingTextInputFormatter(2000)],
          onSubmitted: (_) => _send(),
        ),
        gap,
        Row(
          children: [
            Expanded(
              child: UiButton(
                key: const ValueKey('photo-caption-cancel'),
                label: 'Cancel',
                variant: UiButtonVariant.ghost,
                block: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            SizedBox(width: ui.space2),
            Expanded(
              child: UiButton(
                key: const ValueKey('photo-caption-send'),
                label: 'Send',
                block: true,
                onPressed: _send,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
