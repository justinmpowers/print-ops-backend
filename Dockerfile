# Multi-stage build for Python backend
ARG VERSION=dev
FROM python:3.15-slim as builder

# Set working directory
WORKDIR /app

# Install build dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements and install Python dependencies
COPY requirements.txt .
RUN pip install --no-cache-dir --user -r requirements.txt

# Final stage - minimal runtime image
FROM python:3.15-slim

# Install postgresql-client for pg_isready, and apply Debian security updates released since the
# base image was last rebuilt (the image scan in security-scan.yml flags those).
RUN apt-get update && apt-get upgrade -y \
    && apt-get install -y --no-install-recommends postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# The base image's own pip and setuptools lag behind security fixes, and image scanners flag them.
RUN pip install --no-cache-dir --root-user-action=ignore --upgrade pip setuptools

# Create non-root user for running the application
RUN groupadd -r appuser && useradd -r -g appuser appuser

# Set working directory
WORKDIR /app

# Copy Python dependencies from builder
COPY --from=builder /root/.local /home/appuser/.local

# Copy application code
COPY --chown=appuser:appuser . .

# Copy and set entrypoint script permissions
COPY --chown=appuser:appuser docker-entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# Create necessary directories
RUN mkdir -p /app/data /app/instance && chown -R appuser:appuser /app/data /app/instance

# Redeclare ARG after FROM so it's available in this stage
ARG VERSION=dev

# Set environment variables
ENV PATH=/home/appuser/.local/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    FLASK_CONFIG=production \
    AUTO_MIGRATE=1 \
    APP_VERSION=${VERSION}

# Add labels for container metadata
LABEL version="${VERSION}" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.title="J3D Backend"

# Health check
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD python -c "import requests; requests.get('http://localhost:5000/api/health')" || exit 1

# Switch to non-root user
USER appuser

# Expose port
EXPOSE 5000

# Use entrypoint for database initialization
ENTRYPOINT ["docker-entrypoint.sh"]

# Run the application under a real WSGI server — the Flask dev server used
# here previously is single-threaded and lets one slow outbound request
# (an unresponsive printer, a slow third-party API) block the entire site.
# --no-control-socket: gunicorn 27 (unlike 23) opens a control socket under $HOME, which appuser can't write
# (it logs "Control server error: Permission denied" at every start), and nothing here uses it.
CMD ["gunicorn", "--bind", "0.0.0.0:5000", "--workers", "2", "--threads", "4", "--timeout", "60", "--no-control-socket", "wsgi:app"]
