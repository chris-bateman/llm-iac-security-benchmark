# Serves a directory of iacbench reports (report.html/json/pdf) over plain
# HTTP. Build the reports on the host first with `iacbench-report`, then
# mount that results directory read-only into this container to browse it.
#
#   docker build -t iacbench-reports .
#   docker run --rm -p 8000:8000 -v "$(pwd)/results:/results:ro" iacbench-reports
#
# Includes WeasyPrint's system libraries so `iacbench-report` can also be
# run inside the container if you'd rather generate reports there.
FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    libpango-1.0-0 \
    libpangoft2-1.0-0 \
    libharfbuzz-subset0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY pyproject.toml ./
COPY src ./src
RUN pip install --no-cache-dir -e ".[pdf]"

EXPOSE 8000
ENTRYPOINT ["iacbench-serve", "--host", "0.0.0.0", "--results-root", "/results"]
