import 'package:flutter/material.dart';

import '../app_state.dart';

/// Asks for the name of a new Mendeley folder; null when cancelled.
Future<String?> askFolderName(BuildContext context, {String title = 'New folder'}) async {
  final name = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: name,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Folder name'),
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, name.text), child: const Text('Create')),
      ],
    ),
  );
  name.dispose();
  final n = result?.trim() ?? '';
  return n.isEmpty ? null : n;
}

/// Lets the person tick the Mendeley folders a paper is in (and make a new one). The changes are
/// kept at once and sent to Mendeley with the next sync.
Future<void> editPaperFolders(BuildContext context, AppState app, String paperId, String title) async {
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final folders = app.library.folderPaths();
        final inThem = app.library.foldersOf(paperId);
        return AlertDialog(
          title: const Text('Folders'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              if (folders.isEmpty)
                const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('No folders yet.')),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final (id, path) in folders)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: inThem.contains(id),
                      title: Text(path),
                      onChanged: (v) => setState(() => app.setInFolder(paperId, id, v ?? false)),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.create_new_folder_outlined, size: 18),
              label: const Text('New folder'),
              onPressed: () async {
                final name = await askFolderName(context);
                if (name == null) return;
                final id = app.createFolder(name);
                setState(() => app.setInFolder(paperId, id, true));
              },
            ),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          ],
        );
      },
    ),
  );
}
