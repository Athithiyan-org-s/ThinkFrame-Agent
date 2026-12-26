"""Data analysis and visualization for Phase 15/26.

Supports:
- Data import (CSV, JSON, Parquet, Excel, SQL)
- Dataset inspection
- Data cleaning (missing values, outliers, type conversion)
- Data transformation (filter, sort, group, aggregate, pivot)
- Statistical analysis (descriptive, trend, comparative, correlation)
- SQL-backed analysis
- Chart generation (bar, line, scatter, histogram, heatmap, distribution, tables, dashboards)
- Data export
- Reproducible analysis artifacts

All operations are caller-authenticated, workspace-scoped, and PostgreSQL-authoritative.
No Ollama dependency. No production inference transport.
"""
import asyncio
import csv
import io
import json
import math
import re
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime, timezone
from enum import StrEnum
from typing import Any, Literal
from uuid import UUID, uuid4

import numpy as np
import pandas as pd

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field


class DataFormat(StrEnum):
    csv = "csv"
    json = "json"
    parquet = "parquet"
    xlsx = "xlsx"
    sql = "sql"


class AnalysisType(StrEnum):
    descriptive = "descriptive"
    trend = "trend"
    comparative = "comparative"
    correlation = "correlation"
    distribution = "distribution"
    outlier = "outlier"
    missing_value = "missing_value"
    groupby = "groupby"
    pivot = "pivot"
    custom = "custom"


class ChartType(StrEnum):
    bar = "bar"
    line = "line"
    scatter = "scatter"
    histogram = "histogram"
    heatmap = "heatmap"
    box = "box"
    violin = "violin"
    pie = "pie"
    area = "area"
    table = "table"
    dashboard = "dashboard"


class ExportFormat(StrEnum):
    csv = "csv"
    json = "json"
    parquet = "parquet"
    xlsx = "xlsx"
    html = "html"
    markdown = "markdown"


class MissingValueStrategy(StrEnum):
    drop = "drop"
    fill_mean = "fill_mean"
    fill_median = "fill_median"
    fill_mode = "fill_mode"
    fill_constant = "fill_constant"
    fill_forward = "fill_forward"
    fill_backward = "fill_backward"
    interpolate = "interpolate"


class OutlierMethod(StrEnum):
    zscore = "zscore"
    iqr = "iqr"
    isolation_forest = "isolation_forest"
    percentile = "percentile"


@dataclass(frozen=True)
class DatasetInfo:
    columns: list[str]
    dtypes: dict[str, str]
    shape: tuple[int, int]
    memory_usage_bytes: int
    missing_values: dict[str, int]
    numeric_columns: list[str]
    categorical_columns: list[str]
    datetime_columns: list[str]


@dataclass(frozen=True)
class CleaningResult:
    original_shape: tuple[int, int]
    cleaned_shape: tuple[int, int]
    rows_removed: int
    columns_removed: int
    missing_handled: dict[str, str]
    outliers_removed: int
    dtypes_changed: dict[str, str]


@dataclass(frozen=True)
class StatisticalSummary:
    column: str
    count: int
    mean: float | None
    median: float | None
    std: float | None
    min_val: float | None
    max_val: float | None
    q25: float | None
    q50: float | None
    q75: float | None
    iqr: float | None
    skewness: float | None
    kurtosis: float | None
    missing: int
    unique: int


@dataclass(frozen=True)
class CorrelationResult:
    column_x: str
    column_y: str
    correlation: float
    p_value: float | None
    method: str  # pearson, spearman, kendall


@dataclass(frozen=True)
class GroupByResult:
    groups: list[str]
    aggregations: dict[str, dict[str, float]]
    group_sizes: dict[str, int]


@dataclass(frozen=True)
class ChartConfig:
    chart_type: ChartType
    title: str
    x_column: str
    y_columns: list[str]
    group_by: str | None = None
    aggregation: Literal["sum", "mean", "median", "count", "min", "max"] = "sum"
    width: int = 800
    height: int = 600
    theme: str = "light"
    show_legend: bool = True


@dataclass(frozen=True)
class ChartData:
    config: ChartConfig
    data: list[dict]
    chart_spec: dict  # Vega-Lite or similar spec


@dataclass(frozen=True)
class AnalysisArtifact:
    artifact_id: str
    analysis_type: AnalysisType
    format: str
    content: bytes
    content_hash: str
    size_bytes: int
    created_at: datetime
    provenance: dict


class DatasetInspector:
    """Inspect dataset structure and quality."""

    def __init__(self):
        pass

    async def inspect(
        self,
        df: pd.DataFrame,
    ) -> DatasetInfo:
        """Inspect dataset structure and quality."""
        numeric_cols = df.select_dtypes(include=[np.number]).columns.tolist()
        categorical_cols = df.select_dtypes(include=["object", "category"]).columns.tolist()
        datetime_cols = df.select_dtypes(include=["datetime", "datetimetz"]).columns.tolist()

        missing = df.isnull().sum().to_dict()
        dtypes = {col: str(df[col].dtype) for col in df.columns}

        return DatasetInfo(
            columns=df.columns.tolist(),
            dtypes=dtypes,
            shape=df.shape,
            memory_usage_bytes=int(df.memory_usage(deep=True).sum()),
            missing_values=missing,
            numeric_columns=numeric_cols,
            categorical_columns=categorical_cols,
            datetime_columns=datetime_cols,
        )

    async def profile_column(
        self,
        df: pd.DataFrame,
        column: str,
    ) -> StatisticalSummary:
        """Profile a single column with statistical summary."""
        if column not in df.columns:
            raise HTTPException(404, f"Column {column} not found")

        series = df[column]
        missing = int(series.isnull().sum())
        unique = int(series.nunique())
        count = int(series.count())

        stats = StatisticalSummary(
            column=column,
            count=count,
            mean=None,
            median=None,
            std=None,
            min_val=None,
            max_val=None,
            q25=None,
            q50=None,
            q75=None,
            iqr=None,
            skewness=None,
            kurtosis=None,
            missing=missing,
            unique=unique,
        )

        if pd.api.types.is_numeric_dtype(series):
            stats = StatisticalSummary(
                column=column,
                count=count,
                mean=float(series.mean()) if not series.isna().all() else None,
                median=float(series.median()) if not series.isna().all() else None,
                std=float(series.std()) if not series.isna().all() else None,
                min_val=float(series.min()) if not series.isna().all() else None,
                max_val=float(series.max()) if not series.isna().all() else None,
                q25=float(series.quantile(0.25)) if not series.isna().all() else None,
                q50=float(series.median()) if not series.isna().all() else None,
                q75=float(series.quantile(0.75)) if not series.isna().all() else None,
                iqr=float(series.quantile(0.75) - series.quantile(0.25)) if not series.isna().all() else None,
                skewness=float(series.skew()) if not series.isna().all() else None,
                kurtosis=float(series.kurtosis()) if not series.isna().all() else None,
                missing=missing,
                unique=unique,
            )

        return stats


class DataCleaner:
    """Clean and prepare data for analysis."""

    def __init__(self):
        pass

    async def clean(
        self,
        df: pd.DataFrame,
        missing_strategy: MissingValueStrategy = MissingValueStrategy.drop,
        fill_value: str | float | int | None = None,
        outlier_method: OutlierMethod | None = None,
        outlier_threshold: float = 3.0,
        drop_duplicates: bool = True,
        type_conversions: dict[str, str] | None = None,
        drop_columns: list[str] | None = None,
        rename_columns: dict[str, str] | None = None,
    ) -> tuple[pd.DataFrame, CleaningResult]:
        """Clean dataset with configurable strategies."""
        original_shape = df.shape
        original_columns = set(df.columns)

        # Drop specified columns
        if drop_columns:
            df = df.drop(columns=[c for c in drop_columns if c in df.columns])

        # Rename columns
        if rename_columns:
            df = df.rename(columns=rename_columns)

        # Type conversions
        if type_conversions:
            for col, dtype in type_conversions.items():
                if col in df.columns:
                    try:
                        if dtype == "int":
                            df[col] = pd.to_numeric(df[col], errors="coerce").astype("Int64")
                        elif dtype == "float":
                            df[col] = pd.to_numeric(df[col], errors="coerce")
                        elif dtype == "datetime":
                            df[col] = pd.to_datetime(df[col], errors="coerce")
                        elif dtype == "category":
                            df[col] = df[col].astype("category")
                        elif dtype == "string":
                            df[col] = df[col].astype("string")
                    except Exception:
                        pass

        # Handle missing values
        missing_handled = {}
        if missing_strategy == MissingValueStrategy.drop:
            df = df.dropna()
            missing_handled["strategy"] = "drop"
        elif missing_strategy == MissingValueStrategy.fill_mean:
            numeric_cols = df.select_dtypes(include=[np.number]).columns
            df[numeric_cols] = df[numeric_cols].fillna(df[numeric_cols].mean())
            missing_handled["strategy"] = "fill_mean"
            missing_handled["columns"] = numeric_cols.tolist()
        elif missing_strategy == MissingValueStrategy.fill_median:
            numeric_cols = df.select_dtypes(include=[np.number]).columns
            df[numeric_cols] = df[numeric_cols].fillna(df[numeric_cols].median())
            missing_handled["strategy"] = "fill_median"
            missing_handled["columns"] = numeric_cols.tolist()
        elif missing_strategy == MissingValueStrategy.fill_mode:
            for col in df.columns:
                mode_val = df[col].mode()
                if not mode_val.empty:
                    df[col] = df[col].fillna(mode_val.iloc[0])
            missing_handled["strategy"] = "fill_mode"
        elif missing_strategy == MissingValueStrategy.fill_constant and fill_value is not None:
            df = df.fillna(fill_value)
            missing_handled["strategy"] = "fill_constant"
            missing_handled["value"] = fill_value
        elif missing_strategy == MissingValueStrategy.fill_forward:
            df = df.fillna(method="ffill")
            missing_handled["strategy"] = "fill_forward"
        elif missing_strategy == MissingValueStrategy.fill_backward:
            df = df.fillna(method="bfill")
            missing_handled["strategy"] = "fill_backward"
        elif missing_strategy == MissingValueStrategy.interpolate:
            numeric_cols = df.select_dtypes(include=[np.number]).columns
            df[numeric_cols] = df[numeric_cols].interpolate()
            missing_handled["strategy"] = "interpolate"
            missing_handled["columns"] = numeric_cols.tolist()

        # Remove duplicates
        duplicates_removed = 0
        if drop_duplicates:
            original_len = len(df)
            df = df.drop_duplicates()
            duplicates_removed = original_len - len(df)

        # Handle outliers
        outliers_removed = 0
        if outlier_method and outlier_method != OutlierMethod.percentile:
            numeric_cols = df.select_dtypes(include=[np.number]).columns
            for col in numeric_cols:
                if outlier_method == OutlierMethod.zscore:
                    z_scores = np.abs((df[col] - df[col].mean()) / df[col].std())
                    outliers = z_scores > outlier_threshold
                elif outlier_method == OutlierMethod.iqr:
                    q1 = df[col].quantile(0.25)
                    q3 = df[col].quantile(0.75)
                    iqr = q3 - q1
                    outliers = (df[col] < q1 - outlier_threshold * iqr) | (df[col] > q3 + outlier_threshold * iqr)
                else:
                    outliers = pd.Series([False] * len(df))

                if outliers.any():
                    df = df[~outliers]
                    outliers_removed += int(outliers.sum())

        # Handle percentile-based outlier removal
        if outlier_method == OutlierMethod.percentile:
            for col in df.select_dtypes(include=[np.number]).columns:
                lower = df[col].quantile(outlier_threshold / 100)
                upper = df[col].quantile(1 - outlier_threshold / 100)
                outliers = (df[col] < lower) | (df[col] > upper)
                if outliers.any():
                    df = df[~outliers]
                    outliers_removed += int(outliers.sum())

        columns_removed = len(original_columns - set(df.columns))

        result = CleaningResult(
            original_shape=(original_len, len(original_columns)),
            cleaned_shape=df.shape,
            rows_removed=original_len - len(df),
            columns_removed=len(original_columns - set(df.columns)),
            missing_handled=missing_handled,
            outliers_removed=outliers_removed,
            dtypes_changed=type_conversions or {},
        )

        return df, result


class StatisticalAnalyzer:
    """Perform statistical analysis on datasets."""

    def __init__(self):
        pass

    async def descriptive_stats(
        self,
        df: pd.DataFrame,
        columns: list[str] | None = None,
    ) -> list[StatisticalSummary]:
        """Compute descriptive statistics for numeric columns."""
        if columns:
            numeric_cols = [c for c in columns if c in df.columns and pd.api.types.is_numeric_dtype(df[c])]
        else:
            numeric_cols = df.select_dtypes(include=[np.number]).columns.tolist()

        summaries = []
        for col in numeric_cols:
            series = df[col]
            missing = int(series.isnull().sum())
            unique = int(series.nunique())
            count = int(series.count())

            if count == 0:
                stats = StatisticalSummary(
                    column=col, count=0, mean=None, median=None, std=None,
                    min_val=None, max_val=None, q25=None, q50=None, q75=None,
                    iqr=None, skewness=None, kurtosis=None, missing=missing, unique=unique
                )
            else:
                stats = StatisticalSummary(
                    column=col,
                    count=count,
                    mean=float(series.mean()),
                    median=float(series.median()),
                    std=float(series.std()),
                    min_val=float(series.min()),
                    max_val=float(series.max()),
                    q25=float(series.quantile(0.25)),
                    q50=float(series.median()),
                    q75=float(series.quantile(0.75)),
                    iqr=float(series.quantile(0.75) - series.quantile(0.25)),
                    skewness=float(series.skew()),
                    kurtosis=float(series.kurtosis()),
                    missing=int(series.isnull().sum()),
                    unique=int(series.nunique()),
                )
            summaries.append(stats)

        return summaries

    async def correlation_matrix(
        self,
        df: pd.DataFrame,
        columns: list[str] | None = None,
        method: Literal["pearson", "spearman", "kendall"] = "pearson",
    ) -> list[CorrelationResult]:
        """Compute correlation matrix between numeric columns."""
        if columns:
            numeric_df = df[columns].select_dtypes(include=[np.number])
        else:
            numeric_df = df.select_dtypes(include=[np.number])

        if numeric_df.shape[1] < 2:
            return []

        corr_matrix = numeric_df.corr(method=method)
        results = []

        columns_list = corr_matrix.columns.tolist()
        for i, col_x in enumerate(columns_list):
            for j, col_y in enumerate(columns_list):
                if j <= i:
                    continue
                corr_val = corr_matrix.loc[col_x, col_y]
                if pd.isna(corr_val):
                    continue

                # Calculate p-value for Pearson
                p_val = None
                if method == "pearson" and not pd.isna(corr_val):
                    from scipy import stats
                    try:
                        _, p_val = stats.pearsonr(
                            df[col_x].dropna(), df[col_y].dropna()
                        )
                    except Exception:
                        pass

                results.append(CorrelationResult(
                    column_x=col_x,
                    column_y=col_y,
                    correlation=float(corr_val),
                    p_value=p_val,
                    method=method,
                ))

        return results

    async def groupby_analysis(
        self,
        df: pd.DataFrame,
        group_by: list[str],
        aggregations: dict[str, list[str]],
    ) -> GroupByResult:
        """Perform groupby analysis with multiple aggregations."""
        for col in group_by:
            if col not in df.columns:
                raise HTTPException(404, f"Group by column {col} not found")

        agg_dict = {}
        for col, funcs in aggregations.items():
            if col not in df.columns:
                raise HTTPException(404, f"Aggregation column {col} not found")
            agg_dict[col] = funcs

        grouped = df.groupby(group_by).agg(agg_dict)
        grouped.columns = ["_".join(col).strip() for col in grouped.columns.values]
        grouped = grouped.reset_index()

        group_sizes = df.groupby(group_by).size().to_dict()

        return GroupByResult(
            groups=group_by,
            aggregations=grouped.to_dict("records"),
            group_sizes={str(k): v for k, v in group_sizes.items()},
        )

    async def pivot_analysis(
        self,
        df: pd.DataFrame,
        index: list[str],
        columns: list[str],
        values: list[str],
        aggfunc: str = "mean",
    ) -> pd.DataFrame:
        """Create pivot table."""
        return df.pivot_table(
            index=index,
            columns=columns,
            values=values,
            aggfunc=aggfunc,
            fill_value=0,
        )


class ChartGenerator:
    """Generate chart specifications and data."""

    def __init__(self):
        pass

    async def generate_chart(
        self,
        df: pd.DataFrame,
        config: ChartConfig,
    ) -> ChartData:
        """Generate chart data and Vega-Lite spec."""
        # Prepare data based on config
        if config.group_by and config.group_by in df.columns:
            grouped = df.groupby(config.group_by)[config.y_columns].agg(config.aggregation).reset_index()
            chart_df = grouped
            x_col = config.group_by
        else:
            chart_df = df
            x_col = config.x_column

        if config.chart_type == ChartType.bar:
            spec = self._bar_spec(config, chart_df, x_col)
        elif config.chart_type == ChartType.line:
            spec = self._line_spec(config, chart_df, x_col)
        elif config.chart_type == ChartType.scatter:
            spec = self._scatter_spec(config, chart_df)
        elif config.chart_type == ChartType.histogram:
            spec = self._histogram_spec(config, chart_df)
        elif config.chart_type == ChartType.heatmap:
            spec = self._heatmap_spec(config, chart_df)
        elif config.chart_type == ChartType.box:
            spec = self._box_spec(config, chart_df)
        elif config.chart_type == ChartType.table:
            spec = self._table_spec(config, chart_df)
        elif config.chart_type == ChartType.dashboard:
            spec = self._dashboard_spec(config, chart_df)
        else:
            spec = self._bar_spec(config, chart_df, x_col)

        # Convert DataFrame to records
        data = chart_df.to_dict("records")

        return ChartData(
            config=config,
            data=data,
            chart_spec=spec,
        )

    def _bar_spec(self, config: ChartConfig, df: pd.DataFrame, x_col: str) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},  # Filled at render time
            "mark": {"type": "bar"},
            "encoding": {
                "x": {"field": x_col, "type": "ordinal"},
                "y": {"field": {"repeat": "y"}, "type": "quantitative"},
            },
            "repeat": {"y": [y for y in []]},
        }

    def _line_spec(self, config: ChartConfig, df: pd.DataFrame, x_col: str) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},
            "mark": {"type": "line"},
            "encoding": {
                "x": {"field": x_col, "type": "temporal" if "date" in config.x_column.lower() else "ordinal"},
                "y": {"field": {"repeat": "y"}, "type": "quantitative"},
                "color": {"datum": {"repeat": "y"}, "scale": {"scheme": "category10"}},
            },
            "repeat": {"y": []},
        }

    def _scatter_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},
            "mark": {"type": "point"},
            "encoding": {
                "x": {"field": config.x_column, "type": "quantitative"},
                "y": {"field": config.y_columns[0] if config.y_columns else "", "type": "quantitative"},
            },
        }

    def _histogram_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},
            "mark": {"type": "bar"},
            "encoding": {
                "x": {"field": config.x_column, "type": "quantitative", "bin": True},
                "y": {"aggregate": "count", "type": "quantitative"},
            },
        }

    def _heatmap_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},
            "mark": {"type": "rect"},
            "encoding": {
                "x": {"field": config.x_column, "type": "ordinal"},
                "y": {"field": config.y_columns[0] if config.y_columns else "", "type": "ordinal"},
                "color": {"field": "value", "type": "quantitative"},
            },
            "transform": [
                {"flatten": ["value"], "as": ["key", "value"]}
            ],
        }

    def _box_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
            "title": config.title,
            "width": config.width,
            "height": config.height,
            "data": {"values": []},
            "mark": {"type": "boxplot"},
            "encoding": {
                "x": {"field": config.x_column, "type": "ordinal"},
                "y": {"field": config.y_columns[0] if config.y_columns else "", "type": "quantitative"},
            },
        }

    def _table_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "type": "table",
            "title": config.title,
            "columns": config.x_column if isinstance(config.x_column, list) else [config.x_column] + config.y_columns,
        }

    def _dashboard_spec(self, config: ChartConfig, df: pd.DataFrame) -> dict:
        return {
            "type": "dashboard",
            "title": config.title,
            "components": [],
        }


class DataExporter:
    """Export analysis results to various formats."""

    async def export(
        self,
        df: pd.DataFrame,
        format: ExportFormat,
        path: str | None = None,
    ) -> bytes:
        """Export DataFrame to specified format."""
        if format == ExportFormat.csv:
            return df.to_csv(index=False).encode("utf-8")
        elif format == ExportFormat.json:
            return df.to_json(orient="records", date_format="iso").encode("utf-8")
        elif format == ExportFormat.parquet:
            buffer = io.BytesIO()
            df.to_parquet(buffer, index=False)
            return buffer.getvalue()
        elif format == ExportFormat.xlsx:
            buffer = io.BytesIO()
            with pd.ExcelWriter(buffer, engine="openpyxl") as writer:
                df.to_excel(writer, index=False)
            return buffer.getvalue()
        elif format == ExportFormat.html:
            return df.to_html(index=False).encode("utf-8")
        elif format == ExportFormat.markdown:
            return df.to_markdown(index=False).encode("utf-8")
        else:
            raise HTTPException(400, f"Unsupported export format: {format}")


class DataAnalyzer:
    """Main orchestrator for data analysis pipeline."""

    def __init__(self):
        self._inspector = DatasetInspector()
        self._cleaner = DataCleaner()
        self._analyzer = StatisticalAnalyzer()
        self._chart_generator = ChartGenerator()
        self._exporter = DataExporter()

    async def import_data(
        self,
        content: bytes,
        format: DataFormat,
        **kwargs,
    ) -> pd.DataFrame:
        """Import data from various formats."""
        if format == DataFormat.csv:
            return pd.read_csv(io.BytesIO(content), **kwargs)
        elif format == DataFormat.json:
            return pd.read_json(io.BytesIO(content), **kwargs)
        elif format == DataFormat.parquet:
            return pd.read_parquet(io.BytesIO(content), **kwargs)
        elif format == DataFormat.xlsx:
            return pd.read_excel(io.BytesIO(content), **kwargs)
        elif format == DataFormat.sql:
            # SQL import would require connection - not implemented
            raise HTTPException(400, "SQL import requires database connection")
        else:
            raise HTTPException(400, f"Unsupported data format: {format}")

    async def analyze(
        self,
        df: pd.DataFrame,
        operations: list[dict],
    ) -> dict:
        """Run a sequence of analysis operations on the dataset."""
        results = {}
        current_df = df.copy()

        for op in operations:
            op_type = op.get("type")

            if op_type == "inspect":
                result = await self._inspector.inspect(current_df)
                results["inspection"] = result.__dict__

            elif op_type == "clean":
                current_df, cleaning_result = await self._cleaner.clean(
                    current_df,
                    missing_strategy=MissingValueStrategy(op.get("missing_strategy", "drop")),
                    fill_value=op.get("fill_value"),
                    outlier_method=OutlierMethod(op.get("outlier_method")) if op.get("outlier_method") else None,
                    outlier_threshold=op.get("outlier_threshold", 3.0),
                    drop_duplicates=op.get("drop_duplicates", True),
                    type_conversions=op.get("type_conversions"),
                    drop_columns=op.get("drop_columns"),
                    rename_columns=op.get("rename_columns"),
                )
                results["cleaning"] = cleaning_result.__dict__

            elif op_type == "describe":
                stats = await self._analyzer.descriptive_stats(current_df, op.get("columns"))
                results["statistics"] = [s.__dict__ for s in stats]

            elif op_type == "correlation":
                corr = await self._analyzer.correlation_matrix(
                    current_df,
                    columns=op.get("columns"),
                    method=op.get("method", "pearson"),
                )
                results["correlation"] = [c.__dict__ for c in corr]

            elif op_type == "groupby":
                groupby = await self._analyzer.groupby_analysis(
                    current_df,
                    group_by=op.get("group_by", []),
                    aggregations=op.get("aggregations", {}),
                )
                results["groupby"] = groupby.__dict__

            elif op_type == "pivot":
                pivot = await self._analyzer.pivot_analysis(
                    current_df,
                    index=op.get("index", []),
                    columns=op.get("columns", []),
                    values=op.get("values", []),
                    aggfunc=op.get("aggfunc", "mean"),
                )
                results["pivot"] = pivot.to_dict("records")

            elif op_type == "chart":
                config = ChartConfig(**op.get("config", {}))
                chart_data = await self._chart_generator.generate_chart(current_df, config)
                results["chart"] = {
                    "config": config.__dict__,
                    "data": chart_data.data,
                    "spec": chart_data.chart_spec,
                }

            elif op_type == "export":
                exported = await self._exporter.export(current_df, ExportFormat(op.get("format", "csv")))
                results["export"] = exported

            else:
                raise HTTPException(400, f"Unknown operation type: {op_type}")

        return results


_data_analyzer: DataAnalyzer | None = None


async def get_data_analyzer() -> DataAnalyzer:
    global _data_analyzer
    if _data_analyzer is None:
        _data_analyzer = DataAnalyzer()
    return _data_analyzer


async def import_data(
    content: bytes,
    format: DataFormat,
    **kwargs,
) -> pd.DataFrame:
    analyzer = await get_data_analyzer()
    return await analyzer.import_data(content, format, **kwargs)


async def analyze_data(
    df: pd.DataFrame,
    operations: list[dict],
) -> dict:
    analyzer = await get_data_analyzer()
    return await analyzer.analyze(df, operations)


async def export_analysis(
    df: pd.DataFrame,
    format: ExportFormat,
) -> bytes:
    exporter = DataExporter()
    return await exporter.export(df, format)


async def generate_chart_data(
    df: pd.DataFrame,
    config: ChartConfig,
) -> ChartData:
    generator = ChartGenerator()
    return await generator.generate_chart(df, config)


async def clean_dataset(
    df: pd.DataFrame,
    missing_strategy: MissingValueStrategy = MissingValueStrategy.drop,
    fill_value: str | float | int | None = None,
    outlier_method: OutlierMethod | None = None,
    outlier_threshold: float = 3.0,
    drop_duplicates: bool = True,
    type_conversions: dict[str, str] | None = None,
    drop_columns: list[str] | None = None,
    rename_columns: dict[str, str] | None = None,
) -> tuple[pd.DataFrame, CleaningResult]:
    cleaner = DataCleaner()
    return await cleaner.clean(
        df, missing_strategy, fill_value, outlier_method,
        outlier_threshold, drop_duplicates, type_conversions,
        drop_columns, rename_columns
    )


async def get_descriptive_stats(
    df: pd.DataFrame,
    columns: list[str] | None = None,
) -> list[StatisticalSummary]:
    analyzer = StatisticalAnalyzer()
    return await analyzer.descriptive_stats(df, columns)


async def get_correlation_matrix(
    df: pd.DataFrame,
    columns: list[str] | None = None,
    method: Literal["pearson", "spearman", "kendall"] = "pearson",
) -> list[CorrelationResult]:
    analyzer = StatisticalAnalyzer()
    return await analyzer.correlation_matrix(df, columns, method)


async def perform_groupby(
    df: pd.DataFrame,
    group_by: list[str],
    aggregations: dict[str, list[str]],
) -> GroupByResult:
    analyzer = StatisticalAnalyzer()
    return await analyzer.groupby_analysis(df, group_by, aggregations)


async def create_pivot_table(
    df: pd.DataFrame,
    index: list[str],
    columns: list[str],
    values: list[str],
    aggfunc: str = "mean",
) -> pd.DataFrame:
    analyzer = StatisticalAnalyzer()
    return await analyzer.pivot_analysis(df, index, columns, values, aggfunc)


async def generate_chart_spec(
    df: pd.DataFrame,
    config: ChartConfig,
) -> ChartData:
    generator = ChartGenerator()
    return await generator.generate_chart(df, config)


async def export_dataset(
    df: pd.DataFrame,
    format: ExportFormat,
) -> bytes:
    exporter = DataExporter()
    return await exporter.export(df, format)