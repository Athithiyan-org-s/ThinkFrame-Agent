-- Fixture for the SHA-256 calls used by the application. Fail closed on any other algorithm.
create function digest(bytea, text) returns bytea language plpgsql immutable strict as $$
begin
  if lower($2) <> 'sha256' then raise exception 'Unsupported fixture digest'; end if;
  return sha256($1);
end $$;
create function digest(text, text) returns bytea language sql immutable strict as $$
  select extensions.digest(convert_to($1, 'UTF8'), $2)
$$;
