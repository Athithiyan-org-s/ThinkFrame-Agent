-- Data analysis and visualization for Phase 15/26.
-- Advisory only; PostgreSQL admission remains authoritative.
begin;

-- Dataset inspection and profiling results.
create table if not exists private.data_analysis_inspections (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    dataset_name text not null,
    columns jsonb not null,
    dtypes jsonb not null,
    shape jsonb not null,
    missing_values jsonb not null,
    numeric_columns text[] not null,
    categorical_columns text[] not null,
    datetime_columns text[] not null,
    inspected_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_inspections
    add constraint data_analysis_inspections_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_inspections_workspace_idx on private.data_analysis_inspections(workspace_id, actor_id, inspected_at desc);

alter table private.data_analysis_inspections enable row level security;
create policy data_analysis_inspections_owner_policy on private.data_analysis_inspections
    for all to authenticated using (actor_id = auth.uid());

-- Data cleaning operation results.
create table if not exists private.data_analysis_cleaning (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    original_shape jsonb not null,
    cleaned_shape jsonb not null,
    rows_removed integer not null,
    columns_removed integer not null,
    missing_handled jsonb not null,
    outliers_removed integer not null,
    dtypes_changed jsonb not null,
    cleaned_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_cleaning
    add constraint data_analysis_cleaning_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_cleaning_workspace_idx on private.data_analysis_cleaning(workspace_id, actor_id, cleaned_at desc);

alter table private.data_analysis_cleaning enable row level security;
create policy data_analysis_cleaning_owner_policy on private.data_analysis_cleaning
    for all to authenticated using (actor_id = auth.uid());

-- Statistical summaries for columns.
create table if not exists private.data_analysis_statistics (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    column_name text not null,
    count bigint not null,
    mean double precision,
    median double precision,
    std double precision,
    min_val double precision,
    max_val double precision,
    q25 double precision,
    q50 double precision,
    q75 double precision,
    iqr double precision,
    skewness double precision,
    kurtosis double precision,
    missing bigint not null,
    unique_count bigint not null,
    computed_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_statistics
    add constraint data_analysis_statistics_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_statistics_workspace_idx on private.data_analysis_statistics(workspace_id, actor_id, column_name);

alter table private.data_analysis_statistics enable row level security;
create policy data_analysis_statistics_owner_policy on private.data_analysis_statistics
    for all to authenticated using (actor_id = auth.uid());

-- Correlation matrix results.
create table if not exists private.data_analysis_correlations (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    column_x text not null,
    column_y text not null,
    correlation double precision not null check (correlation >= -1 and correlation <= 1),
    p_value double precision,
    method text not null check (method in ('pearson','spearman','kendall')),
    computed_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_correlations
    add constraint data_analysis_correlations_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_correlations_workspace_idx on private.data_analysis_correlations(workspace_id, actor_id, computed_at desc);

alter table private.data_analysis_correlations enable row level security;
create policy data_analysis_correlations_owner_policy on private.data_analysis_correlations
    for all to authenticated using (actor_id = auth.uid());

-- Groupby analysis results.
create table if not exists private.data_analysis_groupby (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    group_by_columns text[] not null,
    aggregations jsonb not null,
    group_sizes jsonb not null,
    computed_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_groupby
    add constraint data_analysis_groupby_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_groupby_workspace_idx on private.data_analysis_groupby(workspace_id, actor_id, computed_at desc);

alter table private.data_analysis_groupby enable row level security;
create policy data_analysis_groupby_owner_policy on private.data_analysis_groupby
    for all to authenticated using (actor_id = auth.uid());

-- Chart generation configurations and specifications.
create table if not exists private.data_analysis_charts (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    chart_type text not null check (chart_type in ('bar','line','scatter','histogram','heatmap','box','violin','pie','area','table','dashboard')),
    title text not null,
    x_column text not null,
    y_columns text[] not null,
    group_by text,
    aggregation text not null check (aggregation in ('sum','mean','median','count','min','max')) default 'sum',
    width integer not null default 800,
    height integer not null default 600,
    theme text not null default 'light',
    show_legend boolean not null default true,
    vega_spec jsonb not null,
    created_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_charts
    add constraint data_analysis_charts_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_charts_workspace_idx on private.data_analysis_charts(workspace_id, actor_id, created_at desc);

alter table private.data_analysis_charts enable row level security;
create policy data_analysis_charts_owner_policy on private.data_analysis_charts
    for all to authenticated using (actor_id = auth.uid());

-- Data export records.
create table if not exists private.data_analysis_exports (
    id uuid primary key default gen_random_uuid(),
    workspace_id uuid not null,
    actor_id uuid not null,
    export_format text not null check (export_format in ('csv','json','parquet','xlsx','html','markdown')),
    data_hash text not null check (data_hash ~ '^[0-9a-f]{64}$'),
    row_count integer not null,
    column_count integer not null,
    size_bytes bigint not null,
    exported_at timestamptz not null default statement_timestamp()
);

alter table private.data_analysis_exports
    add constraint data_analysis_exports_workspace_fkey foreign key (workspace_id) references public.workspaces(id);

create index if not exists data_analysis_exports_workspace_idx on private.data_analysis_exports(workspace_id, actor_id, exported_at desc);

alter table private.data_analysis_exports enable row level security;
create policy data_analysis_exports_owner_policy on private.data_analysis_exports
    for all to authenticated using (actor_id = auth.uid());

-- Data cleaning operations function.
create function private.record_data_cleaning_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_original_shape jsonb,
    p_cleaned_shape jsonb,
    p_rows_removed integer,
    p_columns_removed integer,
    p_missing_handled jsonb,
    p_outliers_removed integer,
    p_dtypes_changed jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    cleaning_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    cleaning_id := p_id;

    insert into private.data_analysis_cleaning (
        id, workspace_id, actor_id, original_shape, cleaned_shape,
        rows_removed, columns_removed, missing_handled, outliers_removed, dtypes_changed, cleaned_at
    ) values (
        cleaning_id, p_workspace, p_actor, p_original_shape, p_cleaned_shape,
        p_rows_removed, p_columns_removed, p_missing_handled, p_outliers_removed, p_dtypes_changed, statement_timestamp()
    );

    return jsonb_build_object(
        'cleaning_id', cleaning_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'rows_removed', p_rows_removed,
        'columns_removed', p_columns_removed,
        'outliers_removed', p_outliers_removed,
        'state', 'cleaned'
    );
end
$body$;
revoke all on function private.record_data_cleaning_impl(uuid,uuid,uuid,jsonb,jsonb,integer,integer,jsonb,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_data_cleaning_impl(uuid,uuid,uuid,jsonb,jsonb,integer,integer,jsonb,integer,jsonb) to service_role;

create function public.record_data_cleaning(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_original_shape jsonb,
    p_cleaned_shape jsonb,
    p_rows_removed integer,
    p_columns_removed integer,
    p_missing_handled jsonb,
    p_outliers_removed integer,
    p_dtypes_changed jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_data_cleaning_impl(p_id, p_workspace, p_actor, p_original_shape, p_cleaned_shape, p_rows_removed, p_columns_removed, p_missing_handled, p_outliers_removed, p_dtypes_changed);
$$;
revoke all on function public.record_data_cleaning(uuid,uuid,uuid,jsonb,jsonb,integer,integer,jsonb,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_data_cleaning(uuid,uuid,uuid,jsonb,jsonb,integer,integer,jsonb,integer,jsonb) to service_role;

-- Record statistical summary.
create function private.record_statistics_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_column_name text,
    p_count bigint,
    p_mean double precision,
    p_median double precision,
    p_std double precision,
    p_min double precision,
    p_max double precision,
    p_q25 double precision,
    p_q50 double precision,
    p_q75 double precision,
    p_iqr double precision,
    p_skewness double precision,
    p_kurtosis double precision,
    p_missing bigint,
    p_unique bigint
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    stat_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    stat_id := p_id;

    insert into private.data_analysis_statistics (
        id, workspace_id, actor_id, column_name, count, mean, median, std,
        min_val, max_val, q25, q50, q75, iqr, skewness, kurtosis,
        missing, unique_count, computed_at
    ) values (
        stat_id, p_workspace, p_actor, p_column_name, p_count, p_mean,
        p_median, p_std, p_min_val, p_max_val, p_q25, p_q50, p_q75,
        p_iqr, p_skewness, p_kurtosis, p_missing, p_unique_count, statement_timestamp()
    );

    return jsonb_build_object(
        'stat_id', stat_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'column_name', p_column_name,
        'computed_at', statement_timestamp(),
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_statistics_impl(uuid,uuid,uuid,text,bigint,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function private.record_statistics_impl(uuid,uuid,uuid,text,bigint,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,bigint,bigint) to service_role;

create function public.record_statistics(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_column_name text,
    p_count bigint,
    p_mean double precision,
    p_median double precision,
    p_std double precision,
    p_min double precision,
    p_max double precision,
    p_q25 double precision,
    p_q50 double precision,
    p_q75 double precision,
    p_iqr double precision,
    p_skewness double precision,
    p_kurtosis double precision,
    p_missing bigint,
    p_unique bigint
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_statistics_impl(p_id, p_workspace, p_actor, p_column_name, p_count, p_mean, p_median, p_std, p_min, p_max, p_q25, p_q50, p_q75, p_iqr, p_skewness, p_kurtosis, p_missing, p_unique);
$$;
revoke all on function public.record_statistics(uuid,uuid,uuid,text,bigint,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.record_statistics(uuid,uuid,uuid,text,bigint,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,double precision,bigint,bigint) to service_role;

-- Record correlation result.
create function private.record_correlation_impl(
    p_workspace uuid,
    p_actor uuid,
    p_column_x text,
    p_column_y text,
    p_correlation double precision,
    p_p_value double precision,
    p_method text
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    corr_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if p_correlation < -1 or p_correlation > 1 then
        raise exception 'Correlation must be between -1 and 1' using errcode='22023';
    end if;

    if p_method not in ('pearson','spearman','kendall') then
        raise exception 'Invalid correlation method' using errcode='22023';
    end if;

    corr_id := gen_random_uuid();

    insert into private.data_analysis_correlations (
        id, workspace_id, actor_id, column_x, column_y, correlation, p_value, method, computed_at
    ) values (
        corr_id, p_workspace, p_actor, p_column_x, p_column_y, p_correlation, p_p_value, p_method, statement_timestamp()
    );

    return jsonb_build_object(
        'correlation_id', corr_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'column_x', p_column_x,
        'column_y', p_column_y,
        'correlation', p_correlation,
        'p_value', p_p_value,
        'method', p_method,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_correlation_impl(uuid,uuid,text,text,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function private.record_correlation_impl(uuid,uuid,text,text,double precision,double precision,text) to service_role;

create function public.record_correlation(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_column_x text,
    p_column_y text,
    p_correlation double precision,
    p_p_value double precision,
    p_method text
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_correlation_impl(p_workspace, p_actor, p_column_x, p_column_y, p_correlation, p_p_value, p_method)
$$;
revoke all on function public.record_correlation(uuid,uuid,uuid,text,text,double precision,double precision,text) from public,anon,authenticated,service_role;
grant execute on function public.record_correlation(uuid,uuid,uuid,text,text,double precision,double precision,text) to service_role;

-- Record groupby analysis.
create function private.record_groupby_impl(
    p_workspace uuid,
    p_actor uuid,
    p_group_by_columns text[],
    p_aggregations jsonb,
    p_group_sizes jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    groupby_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    groupby_id := gen_random_uuid();

    insert into private.data_analysis_groupby (
        id, workspace_id, actor_id, group_by_columns, aggregations, group_sizes, computed_at
    ) values (
        groupby_id, p_workspace, p_actor, p_group_by_columns, p_aggregations, p_group_sizes, statement_timestamp()
    );

    return jsonb_build_object(
        'groupby_id', groupby_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'group_by_columns', p_group_by_columns,
        'state', 'recorded'
    );
end
$body$;
revoke all on function private.record_groupby_impl(uuid,uuid,text[],jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_groupby_impl(uuid,uuid,text[],jsonb,jsonb) to service_role;

create function public.record_groupby(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_group_by_columns text[],
    p_aggregations jsonb,
    p_group_sizes jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_groupby_impl(p_workspace, p_actor, p_group_by_columns, p_aggregations, p_group_sizes)
$$;
revoke all on function public.record_groupby(uuid,uuid,uuid,text[],jsonb,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_groupby(uuid,uuid,uuid,text[],jsonb,jsonb) to service_role;

-- Record chart generation.
create function private.record_chart_impl(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_chart_type text,
    p_title text,
    p_x_column text,
    p_y_columns text[],
    p_group_by text,
    p_aggregation text,
    p_width integer,
    p_height integer,
    p_theme text,
    p_show_legend boolean,
    p_vega_spec jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    chart_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    chart_id := p_id;

    insert into private.data_analysis_charts (
        id, workspace_id, actor_id, chart_type, title, x_column, y_columns,
        group_by, aggregation, width, height, theme, show_legend, vega_spec, created_at
    ) values (
        chart_id, p_workspace, p_actor, p_chart_type, p_title, p_x_column,
        p_y_columns, p_group_by, p_aggregation, p_width, p_height, p_theme,
        p_show_legend, p_vega_spec, statement_timestamp()
    );

    return jsonb_build_object(
        'chart_id', chart_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'chart_type', p_chart_type,
        'title', p_title,
        'state', 'generated'
    );
end
$body$;
revoke all on function private.record_chart_impl(uuid,uuid,uuid,text,text,text,text[],text,text,integer,integer,text,boolean,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.record_chart_impl(uuid,uuid,uuid,text,text,text,text[],text,text,integer,integer,text,boolean,jsonb) to service_role;

create function public.record_chart(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_chart_type text,
    p_title text,
    p_x_column text,
    p_y_columns text[],
    p_group_by text,
    p_aggregation text,
    p_width integer,
    p_height integer,
    p_theme text,
    p_show_legend boolean,
    p_vega_spec jsonb
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_chart_impl(p_id, p_workspace, p_actor, p_chart_type, p_title, p_x_column, p_y_columns, p_group_by, p_aggregation, p_width, p_height, p_theme, p_show_legend, p_vega_spec);
$$;
revoke all on function public.record_chart(uuid,uuid,uuid,text,text,text,text[],text,text,integer,integer,text,boolean,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_chart(uuid,uuid,uuid,text,text,text,text[],text,text,integer,integer,text,boolean,jsonb) to service_role;

-- Record data export.
create function private.record_data_export_impl(
    p_workspace uuid,
    p_actor uuid,
    p_export_format text,
    p_data_hash text,
    p_row_count integer,
    p_column_count integer,
    p_size_bytes bigint
) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare
    export_id uuid;
begin
    if auth.role() is distinct from 'service_role' then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    export_id := gen_random_uuid();

    insert into private.data_analysis_exports (
        id, workspace_id, actor_id, export_format, data_hash,
        row_count, column_count, size_bytes, exported_at
    ) values (
        export_id, p_workspace, p_actor, p_export_format, p_data_hash,
        p_row_count, p_column_count, p_size_bytes, statement_timestamp()
    );

    return jsonb_build_object(
        'export_id', export_id,
        'workspace_id', p_workspace,
        'actor_id', p_actor,
        'export_format', p_export_format,
        'data_hash', p_data_hash,
        'row_count', p_row_count,
        'column_count', p_column_count,
        'size_bytes', p_size_bytes,
        'state', 'exported'
    );
end
$body$;
revoke all on function private.record_data_export_impl(uuid,uuid,text,text,integer,integer,bigint) from public,anon,authenticated,service_role;
grant execute on function private.record_data_export_impl(uuid,uuid,text,text,integer,integer,bigint) to service_role;

create function public.record_data_export(
    p_id uuid,
    p_workspace uuid,
    p_actor uuid,
    p_export_format text,
    p_data_hash text,
    p_row_count integer,
    p_column_count integer,
    p_size_bytes bigint
) returns jsonb
language sql security invoker set search_path='' as $$
select private.record_data_export_impl(p_workspace, p_actor, p_export_format, p_data_hash, p_row_count, p_column_count, p_size_bytes)
$$;
revoke all on function public.record_data_export(uuid,uuid,uuid,text,text,integer,integer,bigint) from public,anon,authenticated,service_role;
grant execute on function public.record_data_export(uuid,uuid,uuid,text,text,integer,integer,bigint) to service_role;

commit;
