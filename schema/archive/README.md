# Archived Vessels rollback files: do not run

**Do not run any file in this folder. These files are superseded by V10.**

These are the schema rollback files for Vessels V1 through V9 (including V8b). They were written before V10 added the refresh procedure (`vessels.ves10_run_refresh`), the delta rollback (`vessels.ves10_rollback_refresh`), and the V10b labels. Running any of them on the current database would break `public.vessel_detail`, `public.vessel_search`, or the V10 refresh, and some of them drop Vessels tables and data.

They are kept only so the local throwaway test suites can still check each old migration's rollback on a database built up to that version. The tests read them from `schema/archive/`.

To undo a refresh, use `vessels.ves10_rollback_refresh()`. Only the latest applied batch can be rolled back. See the Vessels refresh runbook in the top-level README.

To undo the V10 or V10b migration itself, use `schema/ves10_refresh_rollback.sql` or `schema/ves10b_labels_rollback.sql`, and only with Kyle's own direct approval.

The legacy batch functions `vessels.ves2_apply_batch`, `vessels.ves2_rollback_batch`, `vessels.ves3_apply_ref_batch`, `vessels.ves3_rollback_batch`, `vessels.ves3_extract_from_archive`, `vessels.ves4_apply_batch` and `vessels.ves4_rollback_batch` stay in the database, but `schema/ves10d_retire_legacy.sql` revokes EXECUTE on them from every role except the owner. `vessels.ves10_run_refresh` still calls the three apply functions internally as the owner.

`vessels.ves10b_saved_grant` is an internal table that only `schema/ves10b_labels_rollback.sql` reads, to restore the V10 snapshot-table grants. It is not a run step. Do not read, change or drop it by hand.

Kyle runs every live step himself. A bot runs nothing on live without Kyle's own direct approval.
