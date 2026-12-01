FROM python:3.12-slim

# Run as an unprivileged user; the container never needs root.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin app
WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY hr_api ./hr_api

USER 10001
EXPOSE 8000
CMD ["uvicorn", "--factory", "hr_api.main:create_app_from_env", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"]
