begin;
-- Only record the role, tool, invocation and outcome. The DOI and returned
-- bibliographic values stay out of the persistent activity journal.
alter table private.local_tool_activity drop constraint local_tool_activity_tool_check,
  add constraint local_tool_activity_tool_check
    check(tool in ('sha256','text_stats','line_diff','github_public','crossref_work'));
commit;
