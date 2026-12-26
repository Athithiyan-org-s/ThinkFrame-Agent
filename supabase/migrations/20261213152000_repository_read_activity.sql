begin;
-- Activity is informational. It is never a durable permission or an access token.
alter table private.local_tool_activity drop constraint local_tool_activity_tool_check,
  add constraint local_tool_activity_tool_check check(tool in ('sha256','text_stats','line_diff','github_public'));
commit;
