-- After 20261213164000 and 20261214005000. Keep payloads out of activity.
begin;
alter table private.local_tool_activity
  drop constraint local_tool_activity_tool_check,
  add constraint local_tool_activity_tool_check
    check(tool in ('sha256','text_stats','line_diff','github_public','crossref_work','datacite_record'));
commit;
