import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../translation/domain/models/translation_job.dart';
import '../jobs_strings.dart';

class JobFilters extends StatelessWidget {
  const JobFilters({
    super.key,
    required this.strings,
    required this.search,
    required this.status,
    required this.onSearch,
    required this.onStatus,
  });

  final AppStrings strings;
  final TextEditingController search;
  final TranslationJobStatus? status;
  final VoidCallback onSearch;
  final ValueChanged<TranslationJobStatus?> onStatus;

  @override
  Widget build(BuildContext context) {
    String label(TranslationJobStatus? value) =>
        value == null ? strings.allJobStatuses : strings.jobStatusLabel(value);
    return Material(
      type: MaterialType.transparency,
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: search,
              textInputAction: TextInputAction.search,
              onChanged: (_) => onSearch(),
              decoration: InputDecoration(
                hintText: strings.searchJobs,
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: strings.clearJobSearch,
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () {
                          search.clear();
                          onSearch();
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: MenuAnchor(
              menuChildren: [
                for (final value in [null, ...TranslationJobStatus.values])
                  MenuItemButton(
                    leadingIcon: value == status
                        ? const Icon(Icons.check_rounded, size: 18)
                        : const SizedBox(width: 18),
                    onPressed: () => onStatus(value),
                    child: Text(label(value)),
                  ),
              ],
              builder: (context, menu, child) => Tooltip(
                message: '${strings.filterJobStatus} · ${label(status)}',
                child: TextButton.icon(
                  icon: const Icon(Icons.filter_list_rounded, size: 18),
                  label: Text(label(status), overflow: TextOverflow.ellipsis),
                  onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
