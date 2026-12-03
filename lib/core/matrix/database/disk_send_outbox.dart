import 'dart:io' show PathNotFoundException;

import 'package:file/file.dart';

Future<void> deleteDiskSendOutbox(Directory support) async {
  try {
    await support.childDirectory('send_outbox').delete(recursive: true);
  } on PathNotFoundException {
    return;
  }
}
