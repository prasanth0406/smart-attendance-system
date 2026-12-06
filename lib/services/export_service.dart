import 'dart:io';
import 'dart:isolate';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/attendance_analytics_models.dart';
import '../models/attendance_record.dart';
import '../models/classroom.dart';

/// Generates Excel (.xlsx) and CSV attendance sheets off the UI thread and shares them.
class ExportService {
  ExportService._();

  /// Sanitizes a class name into a filesystem-safe token.
  static String sanitizeFileNamePart(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    final collapsed = cleaned.replaceAll(RegExp(r'_+'), '_').replaceAll(
          RegExp(r'^_|_$'),
          '',
        );
    return collapsed.isEmpty ? 'Class' : collapsed;
  }

  /// Standard class sheet filename: `ClassName_Attendance_2026-12-06.xlsx`.
  static String buildClassFileName(
    String className, {
    required String extension,
    DateTime? date,
  }) {
    final stamp = DateFormat('yyyy-MM-dd').format(date ?? DateTime.now());
    return '${sanitizeFileNamePart(className)}_Attendance_$stamp.$extension';
  }

  /// Generates Excel (.xlsx) bytes for a single class attendance sheet inside an Isolate.
  static Future<List<int>> generateClassAttendanceExcelBytes(
    ClassAttendanceSheet sheet, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    return Isolate.run(
      () => buildClassAttendanceExcelBytesSync(sheet, generatedAt: ts),
    );
  }

  /// Synchronous Excel workbook builder (safe to call from isolates or tests).
  static List<int> buildClassAttendanceExcelBytesSync(
    ClassAttendanceSheet sheet, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    final workbook = Excel.createExcel();
    const defaultSheet = 'Sheet1';
    const targetSheet = 'Attendance';
    workbook.rename(defaultSheet, targetSheet);
    final excelSheet = workbook[targetSheet];

    final sessionHeaders = _buildSessionColumnLabels(sheet.sessions);
    final dateRange = _buildDateRange(sheet.sessions);
    final marksHeader = sheet.classroom.attendanceMaxMarks != null
        ? 'Marks (out of ${Classroom.formatCompactNumber(sheet.classroom.attendanceMaxMarks!)})'
        : 'Marks';

    final titleStyle = CellStyle(
      bold: true,
      fontColorHex: ExcelColor.indigo800,
    );
    final tableHeaderStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.indigo50,
      fontColorHex: ExcelColor.indigo900,
      horizontalAlign: HorizontalAlign.Center,
    );
    final lowAttendanceStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
    );
    final lowAttendancePercentStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
      numberFormat: NumFormat.standard_10,
    );
    final normalPercentStyle = CellStyle(
      numberFormat: NumFormat.standard_10,
    );
    final lowMarksStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
      numberFormat: NumFormat.standard_2,
    );
    final normalMarksStyle = CellStyle(
      numberFormat: NumFormat.standard_2,
    );

    final metaRows = <List<String>>[
      ['Class Name', sheet.classroom.name],
      ['Subject', sheet.classroom.subject],
      ['Teacher', sheet.classroom.teacherName ?? ''],
      ['Date Range', dateRange],
      ['Generated On', DateFormat('yyyy-MM-dd HH:mm').format(ts)],
    ];

    for (int r = 0; r < metaRows.length; r++) {
      _setCell(
        excelSheet,
        col: 0,
        row: r,
        value: TextCellValue(metaRows[r][0]),
        style: titleStyle,
      );
      _setCell(
        excelSheet,
        col: 1,
        row: r,
        value: TextCellValue(metaRows[r][1]),
      );
    }

    const headerRowIndex = 6;
    final headers = <String>[
      'Roll No',
      'Student Name',
      ...sessionHeaders,
      'Present',
      'Late',
      'Absent',
      'Total Sessions',
      'Attendance %',
      marksHeader,
    ];

    for (int c = 0; c < headers.length; c++) {
      _setCell(
        excelSheet,
        col: c,
        row: headerRowIndex,
        value: TextCellValue(headers[c]),
        style: tableHeaderStyle,
      );
    }

    for (int i = 0; i < sheet.students.length; i++) {
      final student = sheet.students[i];
      final r = headerRowIndex + 1 + i;
      final isLow = student.isLowAttendance;
      final rowStyle = isLow ? lowAttendanceStyle : null;

      int col = 0;
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: TextCellValue(student.rollNumber ?? '-'),
        style: rowStyle,
      );
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: TextCellValue(student.name),
        style: rowStyle,
      );

      for (final session in sheet.sessions) {
        final code = _statusCode(student.sessionStatuses[session.id]);
        _setCell(
          excelSheet,
          col: col++,
          row: r,
          value: TextCellValue(code),
          style: rowStyle,
        );
      }

      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: IntCellValue(student.presentCount),
        style: rowStyle,
      );
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: IntCellValue(student.lateCount),
        style: rowStyle,
      );
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: IntCellValue(student.absentCount),
        style: rowStyle,
      );
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: IntCellValue(student.totalSessions),
        style: rowStyle,
      );
      _setCell(
        excelSheet,
        col: col++,
        row: r,
        value: DoubleCellValue(student.percentage / 100.0),
        style: isLow ? lowAttendancePercentStyle : normalPercentStyle,
      );

      if (student.marks != null) {
        _setCell(
          excelSheet,
          col: col++,
          row: r,
          value: DoubleCellValue(student.marks!),
          style: isLow ? lowMarksStyle : normalMarksStyle,
        );
      } else {
        _setCell(
          excelSheet,
          col: col++,
          row: r,
          value: TextCellValue('N/A'),
          style: rowStyle,
        );
      }
    }

    final bytes = workbook.encode();
    if (bytes == null) {
      throw StateError('Failed to encode attendance Excel workbook.');
    }
    return bytes;
  }

  /// Generates CSV content for a single class attendance sheet inside an Isolate.
  static Future<String> generateClassAttendanceCsv(
    ClassAttendanceSheet sheet, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    return Isolate.run(
      () => buildClassAttendanceCsvSync(sheet, generatedAt: ts),
    );
  }

  /// Synchronous CSV builder (safe to call from isolates or tests).
  static String buildClassAttendanceCsvSync(
    ClassAttendanceSheet sheet, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    final sessionHeaders = _buildSessionColumnLabels(sheet.sessions);
    final marksHeader = sheet.classroom.attendanceMaxMarks != null
        ? 'Marks (out of ${Classroom.formatCompactNumber(sheet.classroom.attendanceMaxMarks!)})'
        : 'Marks';

    final rows = <List<dynamic>>[
      ['Class Name', sheet.classroom.name],
      ['Subject', sheet.classroom.subject],
      ['Teacher', sheet.classroom.teacherName ?? ''],
      ['Date Range', _buildDateRange(sheet.sessions)],
      ['Generated On', DateFormat('yyyy-MM-dd HH:mm').format(ts)],
      [],
      [
        'Roll No',
        'Student Name',
        ...sessionHeaders,
        'Present',
        'Late',
        'Absent',
        'Total Sessions',
        'Attendance %',
        marksHeader,
      ],
    ];

    for (final student in sheet.students) {
      rows.add([
        student.rollNumber ?? '-',
        student.name,
        ...sheet.sessions.map((s) => _statusCode(student.sessionStatuses[s.id])),
        student.presentCount,
        student.lateCount,
        student.absentCount,
        student.totalSessions,
        '${student.percentage.toStringAsFixed(2)}%',
        student.marks != null ? student.marks!.toStringAsFixed(2) : 'N/A',
      ]);
    }

    return csv.encode(rows);
  }

  /// Generates an all-classes summary Excel workbook (one row per class per student).
  static Future<List<int>> generateAllClassesSummaryExcelBytes(
    List<ClassAttendanceSheet> sheets, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    return Isolate.run(
      () => buildAllClassesSummaryExcelBytesSync(sheets, generatedAt: ts),
    );
  }

  static List<int> buildAllClassesSummaryExcelBytesSync(
    List<ClassAttendanceSheet> sheets, {
    DateTime? generatedAt,
  }) {
    final ts = generatedAt ?? DateTime.now();
    final workbook = Excel.createExcel();
    workbook.rename('Sheet1', 'All Classes Summary');
    final excelSheet = workbook['All Classes Summary'];

    final titleStyle = CellStyle(bold: true, fontColorHex: ExcelColor.indigo800);
    final tableHeaderStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.indigo50,
      fontColorHex: ExcelColor.indigo900,
    );
    final lowStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
    );
    final lowPctStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
      numberFormat: NumFormat.standard_10,
    );
    final normalPctStyle = CellStyle(numberFormat: NumFormat.standard_10);
    final lowMarksStyle = CellStyle(
      backgroundColorHex: ExcelColor.red50,
      fontColorHex: ExcelColor.red700,
      numberFormat: NumFormat.standard_2,
    );
    final normalMarksStyle = CellStyle(numberFormat: NumFormat.standard_2);

    _setCell(
      excelSheet,
      col: 0,
      row: 0,
      value: TextCellValue('All Classes Attendance Summary'),
      style: titleStyle,
    );
    _setCell(
      excelSheet,
      col: 0,
      row: 1,
      value: TextCellValue('Generated On'),
      style: titleStyle,
    );
    _setCell(
      excelSheet,
      col: 1,
      row: 1,
      value: TextCellValue(DateFormat('yyyy-MM-dd HH:mm').format(ts)),
    );

    const headerRowIndex = 3;
    const headers = [
      'Class',
      'Subject',
      'Teacher',
      'Roll No',
      'Student Name',
      'Present',
      'Late',
      'Absent',
      'Total Sessions',
      'Attendance %',
      'Marks',
      'Max Marks',
    ];
    for (int c = 0; c < headers.length; c++) {
      _setCell(
        excelSheet,
        col: c,
        row: headerRowIndex,
        value: TextCellValue(headers[c]),
        style: tableHeaderStyle,
      );
    }

    int rowIndex = headerRowIndex + 1;
    for (final sheet in sheets) {
      for (final student in sheet.students) {
        final isLow = student.isLowAttendance;
        final rowStyle = isLow ? lowStyle : null;
        int col = 0;

        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: TextCellValue(sheet.classroom.name),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: TextCellValue(sheet.classroom.subject),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: TextCellValue(sheet.classroom.teacherName ?? ''),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: TextCellValue(student.rollNumber ?? '-'),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: TextCellValue(student.name),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: IntCellValue(student.presentCount),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: IntCellValue(student.lateCount),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: IntCellValue(student.absentCount),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: IntCellValue(student.totalSessions),
          style: rowStyle,
        );
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: DoubleCellValue(student.percentage / 100.0),
          style: isLow ? lowPctStyle : normalPctStyle,
        );
        if (student.marks != null) {
          _setCell(
            excelSheet,
            col: col++,
            row: rowIndex,
            value: DoubleCellValue(student.marks!),
            style: isLow ? lowMarksStyle : normalMarksStyle,
          );
        } else {
          _setCell(
            excelSheet,
            col: col++,
            row: rowIndex,
            value: TextCellValue('N/A'),
            style: rowStyle,
          );
        }
        _setCell(
          excelSheet,
          col: col++,
          row: rowIndex,
          value: sheet.classroom.attendanceMaxMarks != null
              ? DoubleCellValue(sheet.classroom.attendanceMaxMarks!)
              : TextCellValue('Not set'),
          style: rowStyle,
        );

        rowIndex++;
      }
    }

    final bytes = workbook.encode();
    if (bytes == null) {
      throw StateError('Failed to encode summary Excel workbook.');
    }
    return bytes;
  }

  /// Writes bytes to temporary directory and opens the native share sheet.
  static Future<void> shareFileBytes({
    required String fileName,
    required List<int> bytes,
    required String mimeType,
    String? shareText,
  }) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: mimeType, name: fileName)],
        text: shareText,
      ),
    );
  }

  static void _setCell(
    Sheet sheet, {
    required int col,
    required int row,
    required CellValue value,
    CellStyle? style,
  }) {
    final cell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
    );
    cell.value = value;
    if (style != null) {
      cell.cellStyle = style;
    }
  }

  static String _statusCode(AttendanceStatus? status) {
    switch (status) {
      case AttendanceStatus.present:
        return 'P';
      case AttendanceStatus.late:
        return 'L';
      case AttendanceStatus.absent:
        return 'A';
      case null:
        return '-';
    }
  }

  static String _buildDateRange(List<SheetSessionColumn> sessions) {
    if (sessions.isEmpty) return 'No sessions yet';
    final first = sessions.first.localDate;
    final last = sessions.last.localDate;
    return first == last ? first : '$first to $last';
  }

  static List<String> _buildSessionColumnLabels(
    List<SheetSessionColumn> sessions,
  ) {
    final dateCounts = <String, int>{};
    for (final s in sessions) {
      dateCounts[s.localDate] = (dateCounts[s.localDate] ?? 0) + 1;
    }
    final seenCounts = <String, int>{};
    return sessions.map((s) {
      final totalForDate = dateCounts[s.localDate] ?? 1;
      if (totalForDate == 1) return s.localDate;
      final index = (seenCounts[s.localDate] ?? 0) + 1;
      seenCounts[s.localDate] = index;
      return '${s.localDate} (#$index)';
    }).toList();
  }
}
