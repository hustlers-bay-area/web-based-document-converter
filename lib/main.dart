import 'dart:async';
import 'dart:html' as html;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Passport Photo Converter',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const HomePage(),
      debugShowCheckedModeBanner: false,
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _status = 'No image selected';
  Uint8List? _previewBytes;
  Uint8List? _resultBytes;
  bool _processing = false;

  // Settings
  int _dpi = 300; // default DPI for cm->px conversion
  final int _maxInputBytes = 10 * 1024 * 1024; // 10 MB
  final int _maxWorkingDimension = 2000; // safe working max dimension in px
  final int _targetKb = 299; // target file size in KB

  // Convert cm to pixels using DPI
  int cmToPx(double cm, int dpi) {
    return ((cm / 2.54) * dpi).round();
  }

  double _bytesToKb(int bytes) => bytes / 1024.0;

  // Pick file using browser file picker
  void _pickFile() {
    final uploadInput = html.FileUploadInputElement();
    uploadInput.accept = 'image/*';
    uploadInput.click();
    uploadInput.onChange.listen((_) async {
      final files = uploadInput.files;
      if (files == null || files.isEmpty) return;
      final file = files.first;
      setState(() {
        _status = 'Selected: ${file.name}';
        _previewBytes = null;
        _resultBytes = null;
      });
      await _handleFile(file);
    });
  }

  // Read file bytes
  Future<Uint8List> _readFileBytes(html.File file) {
    final reader = html.FileReader();
    final completer = Completer<Uint8List>();
    reader.readAsArrayBuffer(file);
    reader.onLoad.listen((_) {
      final result = reader.result;
      if (result is Uint8List) {
        completer.complete(result);
      } else if (result is ByteBuffer) {
        completer.complete(Uint8List.view(result));
      } else {
        completer.completeError('Unable to read file bytes');
      }
    });
    reader.onError.listen((e) => completer.completeError(e));
    return completer.future;
  }

  // Main handler
  Future<void> _handleFile(html.File file) async {
    setState(() {
      _processing = true;
      _status = 'Reading file...';
    });

    try {
      Uint8List bytes = await _readFileBytes(file);

      // Quick preview of original (scaled by browser) for user feedback
      setState(() => _previewBytes = bytes);

      // If input is > 10 MB, downscale to safe working size first
      if (bytes.lengthInBytes > _maxInputBytes) {
        setState(() => _status = 'Large file detected. Downscaling for safe processing...');
        bytes = await _downscaleLargeImage(bytes);
        setState(() => _status = 'Downscale complete. Processing...');
      }

      // Process to target physical size and compress to <= 299 KB
      final result = await _convertToTarget(bytes,
          targetCmW: 3.5, targetCmH: 4.5, dpi: _dpi, targetKb: _targetKb);

      if (result != null) {
        setState(() {
          _resultBytes = result;
          _status =
              'Done: ${_bytesToKb(result.lengthInBytes).toStringAsFixed(1)} KB';
        });
      } else {
        setState(() => _status = 'Failed to process image');
      }
    } catch (e) {
      setState(() => _status = 'Error: $e');
    } finally {
      setState(() => _processing = false);
    }
  }

  // Downscale very large images to a safe working dimension while preserving aspect ratio
  Future<Uint8List> _downscaleLargeImage(Uint8List bytes) async {
    // Decode image
    final original = img.decodeImage(bytes);
    if (original == null) return bytes;

    final w = original.width;
    final h = original.height;
    final maxDim = _maxWorkingDimension;

    if (w <= maxDim && h <= maxDim) {
      return bytes; // already safe
    }

    // Compute scale factor to fit within maxDim
    final scale = maxDim / (w > h ? w : h);
    final newW = (w * scale).round();
    final newH = (h * scale).round();

    final resized = img.copyResize(original, width: newW, height: newH, interpolation: img.Interpolation.cubic);

    // Encode back to JPEG at high quality to preserve visual fidelity
    final encoded = img.encodeJpg(resized, quality: 92);
    return Uint8List.fromList(encoded);
  }

  // Convert to target cm dimensions and compress to targetKb using binary search on quality
  Future<Uint8List?> _convertToTarget(Uint8List inputBytes,
      {required double targetCmW,
      required double targetCmH,
      required int dpi,
      required int targetKb}) async {
    setState(() => _status = 'Decoding image...');
    final original = img.decodeImage(inputBytes);
    if (original == null) {
      setState(() => _status = 'Unsupported image format');
      return null;
    }

    // Compute target pixel dimensions
    final targetW = cmToPx(targetCmW, dpi);
    final targetH = cmToPx(targetCmH, dpi);

    setState(() => _status = 'Resizing to ${targetW}×${targetH} px...');
    final resized = img.copyResize(original,
        width: targetW, height: targetH, interpolation: img.Interpolation.cubic);

    // Binary search for JPEG quality that yields <= targetKb
    setState(() => _status = 'Compressing to ≤ ${targetKb} KB...');
    final maxBytes = targetKb * 1024;
    int low = 10; // minimum quality
    int high = 95; // maximum quality
    Uint8List bestResult = Uint8List.fromList(img.encodeJpg(resized, quality: low));
    int bestQuality = low;

    // If highest quality already fits, return it
    final highEncoded = Uint8List.fromList(img.encodeJpg(resized, quality: high));
    if (highEncoded.lengthInBytes <= maxBytes) {
      bestResult = highEncoded;
      bestQuality = high;
      setState(() => _status = 'Target reached at quality $high');
      return bestResult;
    }

    // Binary search loop with a cap on iterations
    for (int i = 0; i < 7; i++) {
      final mid = ((low + high) / 2).round();
      setState(() => _status = 'Trying quality $mid...');
      final encoded = Uint8List.fromList(img.encodeJpg(resized, quality: mid));
      final len = encoded.lengthInBytes;

      if (len <= maxBytes) {
        // fits — try higher quality
        bestResult = encoded;
        bestQuality = mid;
        low = mid + 1;
      } else {
        // too big — lower quality
        high = mid - 1;
      }

      // small break if low > high
      if (low > high) break;
    }

    // If bestResult still larger than maxBytes (rare), do a final linear fallback
    if (bestResult.lengthInBytes > maxBytes) {
      setState(() => _status = 'Final fallback: reducing quality stepwise...');
      int q = bestQuality;
      while (q >= 10) {
        final encoded = Uint8List.fromList(img.encodeJpg(resized, quality: q));
        if (encoded.lengthInBytes <= maxBytes) {
          bestResult = encoded;
          break;
        }
        q -= 5;
      }
    }

    setState(() => _status =
        'Finished compression: ${_bytesToKb(bestResult.lengthInBytes).toStringAsFixed(1)} KB (quality $bestQuality)');
    return bestResult;
  }

  // Download the result as a file
  void _downloadResult() {
    if (_resultBytes == null) return;
    final blob = html.Blob([_resultBytes], 'image/jpeg');
    final url = html.Url.createObjectUrlFromBlob(blob);
    final anchor = html.AnchorElement(href: url)
      ..download = 'converted.jpg'
      ..click();
    html.Url.revokeObjectUrl(url);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Photo to 3.5×4.5 cm JPEG'),
        centerTitle: true,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Card(
              elevation: 8,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Header
                    Row(
                      children: [
                        const Icon(Icons.photo_size_select_small, size: 36),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: const [
                              Text('Passport Photo Converter', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                              SizedBox(height: 4),
                              Text('Convert any image to 3.5×4.5 cm JPEG ≤ 299 KB', style: TextStyle(color: Colors.black54)),
                            ],
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: _processing ? null : _pickFile,
                          icon: const Icon(Icons.upload_file),
                          label: const Text('Choose Image'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    // DPI selector and info
                    Row(
                      children: [
                        const Text('DPI', style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 12),
                        DropdownButton<int>(
                          value: _dpi,
                          items: [72, 150, 300, 600].map((d) => DropdownMenuItem(value: d, child: Text('$d'))).toList(),
                          onChanged: _processing ? null : (v) => setState(() => _dpi = v ?? 300),
                        ),
                        const SizedBox(width: 16),
                        Expanded(child: Text(_status, style: const TextStyle(color: Colors.black54))),
                      ],
                    ),

                    const SizedBox(height: 18),

                    // Preview and result
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Original preview
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Original Preview', style: TextStyle(fontWeight: FontWeight.w600)),
                              const SizedBox(height: 8),
                              Container(
                                height: 180,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: Colors.grey[100],
                                  border: Border.all(color: Colors.grey.shade300),
                                ),
                                child: _previewBytes == null
                                    ? const Center(child: Text('No image'))
                                    : Image.memory(_previewBytes!, fit: BoxFit.contain),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),

                        // Result preview
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Result Preview', style: TextStyle(fontWeight: FontWeight.w600)),
                              const SizedBox(height: 8),
                              Container(
                                height: 180,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  color: Colors.grey[50],
                                  border: Border.all(color: Colors.grey.shade300),
                                ),
                                child: _resultBytes == null
                                    ? Center(child: Text(_processing ? 'Processing...' : 'No result yet', style: TextStyle(color: Colors.black54)))
                                    : Image.memory(_resultBytes!, fit: BoxFit.contain),
                              ),
                              const SizedBox(height: 8),
                              if (_resultBytes != null)
                                Text('Size: ${_bytesToKb(_resultBytes!.lengthInBytes).toStringAsFixed(1)} KB'),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 18),

                    // Actions
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        ElevatedButton.icon(
                          onPressed: (_resultBytes == null || _processing) ? null : _downloadResult,
                          icon: const Icon(Icons.download),
                          label: const Text('Download JPEG'),
                        ),
                        const SizedBox(width: 12),
                        TextButton(
                          onPressed: _processing ? null : () {
                            setState(() {
                              _previewBytes = null;
                              _resultBytes = null;
                              _status = 'No image selected';
                            });
                          },
                          child: const Text('Reset'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
