-- A bounded 15-node graph can have at most fourteen predecessor references.
begin;
alter table private.route_decisions drop constraint route_decisions_peers_check;
alter table private.route_decisions add constraint route_decisions_peers_check
  check(jsonb_typeof(peers)='array' and jsonb_array_length(peers)<=14);
commit;
