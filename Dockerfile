FROM public.ecr.aws/docker/library/python:3.12-slim

WORKDIR /app

COPY app.py .

RUN pip install fastapi uvicorn boto3

CMD ["uvicorn","app:app","--host","0.0.0.0","--port","8080"]