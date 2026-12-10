FROM docker.io/library/python:3.13-slim
WORKDIR /app
COPY app.py index.html style.css ./
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
USER 10001:10001
EXPOSE 8080
CMD ["python", "app.py"]
