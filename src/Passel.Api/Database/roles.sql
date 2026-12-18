-- Creates Passel's two database roles and makes the first the database's owner (docs/database.md):
--
--   passel_owner  owns the database, so it can create the passel schema and everything in it. db-migrate connects
--                 as this role. It is not a superuser and can't create roles or databases.
--   passel_api    the API's login outside Development. db-migrate grants it data access to the passel schema:
--                 SELECT, INSERT, UPDATE and DELETE on the tables, the sequences, and EXECUTE on the functions. It
--                 owns nothing, so it can't create, change or drop anything there.
--
-- Run it as a superuser, connected to Passel's database, before the first db-migrate. Every statement may run any
-- number of times, and puts back an attribute that was changed by hand. It sets no passwords: whatever runs it sets
-- them afterwards with ALTER ROLE ... PASSWORD, from the deploy's secrets.

do $$
begin
    if not exists (select from pg_catalog.pg_roles where rolname = 'passel_owner') then
        create role passel_owner;
    end if;

    if not exists (select from pg_catalog.pg_roles where rolname = 'passel_api') then
        create role passel_api;
    end if;
end
$$;

alter role passel_owner login nosuperuser nocreatedb nocreaterole noreplication nobypassrls;
alter role passel_api login nosuperuser nocreatedb nocreaterole noreplication nobypassrls;

-- Since PostgreSQL 15 the public schema belongs to the database's owner, and others may not create objects in it
do $$
begin
    execute format('alter database %I owner to passel_owner', current_database());
end
$$;
