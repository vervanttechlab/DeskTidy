## Done
Release build includes the DeskTidy folder-and-check icon. Standalone app installed at ~/Applications/DeskTidy.app.
Eligible non-empty folders can be marked from their parent list. Background inspection records recursive count, size and tree identity. Confirmation rechecks contents and protection. Nested marked items count once.
Live storage overview shows direct-file logical sizes, volume free space, type breakdown and global largest-first sorting. Snapshot comparisons start with Save first review. The preview shows position in the filtered list. Persistent folder protection includes descendants; queue review shows activity and rechecks any recorded surviving copy before deletion.
The current location and preview row have explicit selection styling. The preview shows available Spotlight last-use and use-count metadata and filesystem modification time. Recent activity (30 days) or 3 recorded uses suggest keeping. Missing data does not justify removal.
File rows in both tabs show type icons. My files checks selection protection off the UI thread and revalidates on Delete. An optimized listing benchmark over 1,000 empty local files took 0.146–0.210 s across three runs.
My files opens real Downloads and lists immediate entries, including folders, hidden files, unknown extensions and links. Browse Home or choose another folder. The live action bar and focused list share Keep and Queue actions. The first file receives focus, arrows browse, Space toggles a visible deletion mark on the current row, Return opens the saved selection at any time, and the preview fades unless Reduce Motion is on. The saved queue shows original paths and logical bytes, supports preview and removal, and requires confirmation before permanent deletion. Finalization rechecks file identity and project protection. On-demand copy search compares same-size candidates in a selected folder, excluding queued paths and hard links.
Native sample PDF review with directory filters, byte-for-byte duplicate checks, Keep, simulated Trash, session Undo, persisted decisions and storage estimates.
Downloads includes PDF, PNG, MP4, CSV and ZIP samples, grouped by type. Bundled files use native Quick Look.
Directory list shows total files and remaining reviews. Clicking a row previews it. Keep, Delete and Undo synchronize the highlighted row.

## Next
Check native list key handling, Quick Look transitions and queue presentation on the user’s Mac with disposable files.
## Decisions
The prototype generates four PDFs in memory and bundles four other sample files. Sample review paths and storage changes are simulated. Empty demo Trash finalizes the demo deletion. Reset restores all samples.
