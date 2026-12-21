import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../services/arrhythmia_report_service.dart';

class ArrhythmiaReportScreen extends StatelessWidget {
  const ArrhythmiaReportScreen({super.key, required this.report});
  final ArrhythmiaReport report;

  @override
  Widget build(BuildContext context) {
    // A local Material host supplies the Material theme/localizations required
    // by PdfPreview without changing the surrounding Cupertino app.
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF10364C)),
      ),
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Report Preview'),
          leading: BackButton(onPressed: () => Navigator.of(context).pop()),
        ),
        body: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Text(
                'Use the share icon to save the PDF to Files or send it '
                'through an installed app. The report contains health-related data.',
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: PdfPreview(
                build: (_) async => report.bytes,
                initialPageFormat: PdfPageFormat.a4,
                pdfFileName: report.filename,
                allowSharing: true,
                allowPrinting: true,
                canChangePageFormat: false,
                canChangeOrientation: false,
                canDebug: false,
                maxPageWidth: 760,
                onError: (_, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('PDF preview unavailable: $error'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
