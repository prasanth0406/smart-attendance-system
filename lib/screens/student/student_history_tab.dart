import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/utils/app_utils.dart';
import '../../models/attendance_record.dart';
import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/loading_skeleton.dart';
import '../../widgets/status_badge.dart';

/// Student History tab displaying attendance records with class and status filters.
class StudentHistoryTab extends StatefulWidget {
  const StudentHistoryTab({super.key});

  @override
  State<StudentHistoryTab> createState() => _StudentHistoryTabState();
}

class _StudentHistoryTabState extends State<StudentHistoryTab> {
  String? _selectedClassId;
  AttendanceStatus? _selectedStatus;

  @override
  Widget build(BuildContext context) {
    final studentId = context.watch<AuthProvider>().profile?.id;
    final student = context.watch<StudentProvider>();
    final theme = Theme.of(context);

    final filtered = student.history.where((record) {
      if (_selectedClassId != null && record.classId != _selectedClassId) {
        return false;
      }
      if (_selectedStatus != null && record.status != _selectedStatus) {
        return false;
      }
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Attendance History'),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (studentId != null) {
            await student.loadAll(studentId);
          }
        },
        child: student.isLoading && student.history.isEmpty
            ? const LoadingSkeletonList()
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (student.classes.isNotEmpty) ...[
                    DropdownButtonFormField<String?>(
                      initialValue: _selectedClassId,
                      decoration: const InputDecoration(
                        labelText: 'Filter by Class',
                        prefixIcon: Icon(Icons.filter_list_rounded),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('All Classes'),
                        ),
                        ...student.classes.map(
                          (c) => DropdownMenuItem<String?>(
                            value: c.id,
                            child: Text('${c.name} (${c.subject})'),
                          ),
                        ),
                      ],
                      onChanged: (value) =>
                          setState(() => _selectedClassId = value),
                    ),
                    const SizedBox(height: 12),
                  ],
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        FilterChip(
                          label: const Text('All'),
                          selected: _selectedStatus == null,
                          onSelected: (_) =>
                              setState(() => _selectedStatus = null),
                        ),
                        const SizedBox(width: 8),
                        ...AttendanceStatus.values.map(
                          (status) => Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: FilterChip(
                              label: Text(status.label),
                              selected: _selectedStatus == status,
                              onSelected: (_) => setState(
                                () => _selectedStatus =
                                    _selectedStatus == status ? null : status,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (filtered.isEmpty)
                    EmptyState(
                      icon: Icons.history_rounded,
                      title: 'No attendance records found',
                      subtitle: student.history.isEmpty
                          ? 'Your attendance check-ins will appear here.'
                          : 'Try clearing your active filters.',
                    )
                  else
                    ...filtered.map(
                      (record) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Card(
                          child: ListTile(
                            title: Text(
                              record.className ?? 'Class Session',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Text(
                              '${record.subject != null ? '${record.subject} • ' : ''}${AppUtils.formatDateTime(record.markedAt)}',
                              style: theme.textTheme.bodySmall,
                            ),
                            trailing: StatusBadge(
                              status: record.status,
                              compact: true,
                            ),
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
