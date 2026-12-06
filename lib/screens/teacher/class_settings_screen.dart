import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/utils/app_utils.dart';
import '../../models/classroom.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';

/// Teacher screen to edit class schedule (days, start/end time), max marks, and late weight.
class ClassSettingsScreen extends StatefulWidget {
  const ClassSettingsScreen({super.key, required this.classroom});

  final Classroom classroom;

  @override
  State<ClassSettingsScreen> createState() => _ClassSettingsScreenState();
}

class _ClassSettingsScreenState extends State<ClassSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  late final Set<int> _selectedDays;
  late TimeOfDay _startTime;
  late TimeOfDay _endTime;
  late final TextEditingController _maxMarksCtrl;
  late double _lateCountsAs;

  @override
  void initState() {
    super.initState();
    _selectedDays = widget.classroom.daysOfWeek.toSet();
    final parsedStart = Classroom.parseTimeParts(widget.classroom.startTime);
    final parsedEnd = Classroom.parseTimeParts(widget.classroom.endTime);
    _startTime = parsedStart != null
        ? TimeOfDay(hour: parsedStart.$1, minute: parsedStart.$2)
        : const TimeOfDay(hour: 9, minute: 0);
    _endTime = parsedEnd != null
        ? TimeOfDay(hour: parsedEnd.$1, minute: parsedEnd.$2)
        : const TimeOfDay(hour: 10, minute: 0);
    _maxMarksCtrl = TextEditingController(
      text: widget.classroom.attendanceMaxMarks != null
          ? Classroom.formatCompactNumber(widget.classroom.attendanceMaxMarks!)
          : '',
    );
    _lateCountsAs = widget.classroom.lateCountsAs.clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    _maxMarksCtrl.dispose();
    super.dispose();
  }

  String _formatDbTime(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

  bool get _isTimeOrderValid {
    final startMins = _startTime.hour * 60 + _startTime.minute;
    final endMins = _endTime.hour * 60 + _endTime.minute;
    return endMins > startMins;
  }

  Future<void> _pickTime({required bool isStart}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isStart ? _startTime : _endTime,
    );
    if (picked != null) {
      setState(() {
        if (isStart) {
          _startTime = picked;
        } else {
          _endTime = picked;
        }
      });
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_selectedDays.isEmpty) {
      AppUtils.showSnackBar(
        context,
        'Select at least one class day.',
        isError: true,
      );
      return;
    }
    if (!_isTimeOrderValid) {
      AppUtils.showSnackBar(
        context,
        'End time must be after start time.',
        isError: true,
      );
      return;
    }

    final teacherId = context.read<AuthProvider>().profile?.id;
    if (teacherId == null) return;

    final rawMarks = _maxMarksCtrl.text.trim();
    final double? maxMarks = rawMarks.isEmpty ? null : double.tryParse(rawMarks);
    final sortedDays = _selectedDays.toList()..sort();

    final provider = context.read<TeacherProvider>();
    final updated = await provider.updateClassSettings(
      teacherId: teacherId,
      classId: widget.classroom.id,
      daysOfWeek: sortedDays,
      startTime: _formatDbTime(_startTime),
      endTime: _formatDbTime(_endTime),
      timezone: widget.classroom.timezone,
      attendanceMaxMarks: maxMarks,
      lateCountsAs: Classroom.round2(_lateCountsAs),
    );

    if (!mounted) return;
    if (updated != null) {
      AppUtils.showSnackBar(
        context,
        'Class schedule & grading settings saved.',
        isSuccess: true,
      );
      Navigator.of(context).pop(updated);
    } else {
      AppUtils.showSnackBar(
        context,
        provider.errorMessage ?? 'Could not save settings.',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final teacher = context.watch<TeacherProvider>();
    final parsedMaxMarks = double.tryParse(_maxMarksCtrl.text.trim());
    final previewMarks =
        (parsedMaxMarks != null && parsedMaxMarks > 0)
            ? Classroom.computeMarks(percentage: 80.0, maxMarks: parsedMaxMarks)
            : null;

    return Scaffold(
      appBar: AppBar(title: Text('${widget.classroom.name} Settings')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Weekly Schedule (${widget.classroom.timezone})',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: Classroom.weekdayShortLabels.entries.map((e) {
                        final selected = _selectedDays.contains(e.key);
                        return FilterChip(
                          label: Text(e.value),
                          selected: selected,
                          onSelected: (value) {
                            setState(() {
                              if (value) {
                                _selectedDays.add(e.key);
                              } else {
                                _selectedDays.remove(e.key);
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _pickTime(isStart: true),
                            icon: const Icon(Icons.schedule_rounded),
                            label: Text('Start: ${_startTime.format(context)}'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => _pickTime(isStart: false),
                            icon: const Icon(Icons.schedule_outlined),
                            label: Text('End: ${_endTime.format(context)}'),
                          ),
                        ),
                      ],
                    ),
                    if (!_isTimeOrderValid) ...[
                      const SizedBox(height: 8),
                      Text(
                        'End time must be after start time.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Attendance Marks & Late Policy',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _maxMarksCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Attendance marks (out of)',
                        hintText: 'Optional, e.g. 5 or 10 (leave blank for none)',
                        prefixIcon: Icon(Icons.grade_outlined),
                      ),
                      validator: (value) {
                        final trimmed = value?.trim() ?? '';
                        if (trimmed.isEmpty) return null;
                        final numVal = double.tryParse(trimmed);
                        if (numVal == null || numVal <= 0 || numVal > 1000) {
                          return 'Enter a valid positive number (or leave blank)';
                        }
                        return null;
                      },
                    ),
                    if (previewMarks != null && parsedMaxMarks != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primaryContainer.withValues(
                            alpha: 0.45,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          'Example: 80% attendance = ${Classroom.formatCompactNumber(previewMarks)} / ${Classroom.formatCompactNumber(parsedMaxMarks)} marks',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Late counts as',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${(_lateCountsAs * 100).round()}% (${_lateCountsAs.toStringAsFixed(2)} present)',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: _lateCountsAs,
                      min: 0.0,
                      max: 1.0,
                      divisions: 4,
                      label: _lateCountsAs.toStringAsFixed(2),
                      onChanged: (v) => setState(() => _lateCountsAs = v),
                    ),
                    Text(
                      'Formula: Percentage = (Present + Late × ${_lateCountsAs.toStringAsFixed(2)}) / Total Sessions × 100',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: teacher.isSubmitting ? null : _save,
              icon: teacher.isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_rounded),
              label: const Text('Save Class Settings'),
            ),
          ],
        ),
      ),
    );
  }
}
