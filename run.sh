# clickhouse-connect: --python 3.12 --shards 4; 0 = lint, types, unit tests with the Rust core, 1/2 = integration tests with the python/rust codec, 3 = new tests on the code before the last commit
export CLICKHOUSE_CONNECT_TEST_CH_VERSION=26.3 CLICKHOUSE_CONNECT_TEST_DOCKER=False CLICKHOUSE_CONNECT_TEST_TLS=1 SQLALCHEMY_SILENCE_UBER_WARNING=1
[ $SHARD = 0 ] || docker compose -f docker-compose.yml up -d --wait > /tmp/dc.log 2>&1 &
pip -q install -r tests/test_requirements.txt maturin; pip -q install -e . --no-deps; python setup.py build_ext --inplace > /tmp/b.log 2>&1 || { tail -20 /tmp/b.log; exit 1; }
maturin build --release --locked -m rust/ch-core-py/Cargo.toml -o cw > /tmp/m.log 2>&1 || { tail -20 /tmp/m.log; exit 1; }
pip -q install cw/*.whl; wait || { tail /tmp/dc.log; exit 1; }
echo "127.0.0.1 server1.clickhouse.test" | sudo tee -a /etc/hosts > /dev/null
rc=0
if [ $SHARD = 1 ]; then python - <<'P'
import clickhouse_connect
c=clickhouse_connect.get_client()
c.command("CREATE TABLE sa (k Int64, a SimpleAggregateFunction(anyLast, Nullable(Int64)), b SimpleAggregateFunction(groupArrayArray, Array(Int64)), m SimpleAggregateFunction(maxMap, Map(Int64, Int64)), n SimpleAggregateFunction(anyLast, Int64)) ENGINE AggregatingMergeTree ORDER BY k")
c.command("INSERT INTO sa VALUES (1, 5, [1,2], map(1,2), 7)")
q="SELECT sa.* FROM (SELECT arrayJoin([1,2,3]) AS k) AS l LEFT JOIN sa ON l.k = sa.k ORDER BY l.k SETTINGS join_use_nulls = 1"
r=c.query(q); print("SERVER TYPES", [t.name for t in r.column_types]); print(r.result_rows); d=c.query_df(q); print(d, d.dtypes)
P
fi
if [ $SHARD = 0 ]; then
  ruff format --diff clickhouse_connect tests examples setup.py || rc=1; ruff check clickhouse_connect tests examples setup.py || rc=1; mypy || rc=1
  pytest -q -n 4 tests/unit_tests --ignore tests/unit_tests/test_driver/test_httpclient.py > /tmp/u.log 2>&1 || rc=1; grep -E "^(FAILED|ERROR)" /tmp/u.log | cut -c1-260 || true; tail -3 /tmp/u.log; exit $rc; fi
if [ $SHARD = 3 ]; then
  git fetch -q --depth 2 origin "$(git rev-parse HEAD)"; git checkout -q HEAD~1 -- clickhouse_connect
  pytest -q tests/unit_tests/test_driver/test_rustnumpy_buffers.py tests/unit_tests/test_driver/test_native_read.py 2>&1 | grep -E "^FAILED|passed|failed" | cut -c1-230 || true
  for c in python rust; do echo "== $c"; CLICKHOUSE_CONNECT_NATIVE_CODEC=$c pytest -q tests/integration_tests/test_pandas.py 2>&1 | grep -E "^FAILED|passed|failed" | cut -c1-260 || true; done; exit; fi
[ $SHARD = 1 ] && export CLICKHOUSE_CONNECT_NATIVE_CODEC=python || export CLICKHOUSE_CONNECT_NATIVE_CODEC=rust
pytest -q -n 4 tests/integration_tests 2>&1 | tail -40
