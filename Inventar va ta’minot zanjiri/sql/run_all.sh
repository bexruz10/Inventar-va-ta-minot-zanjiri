set -euo pipefail
DB="${1:?usage: ./run_all.sh <database>}"
cd "$(dirname "$0")"
for f in 01_schema.sql 02_seed_data.sql 03_views.sql 05_data_quality_checks.sql 04_analysis_queries.sql; do
  echo "=== $f ==="; psql -X -v ON_ERROR_STOP=1 -d "$DB" -f "$f"
done
