# STACK.md I.9: the jobs, `make restore` and the jobs' tests.
FROM postgres:16.16-alpine@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d
RUN apk add --no-cache age flock jq supercronic tzdata
COPY . /jobs
ENTRYPOINT ["sh", "/jobs/start.sh"]
