FROM alpine:3.18
RUN apk add --no-cache ca-certificates tzdata
COPY ./app /app
WORKDIR /app
EXPOSE 9090
ENTRYPOINT ["/app/entrypoint.sh"]
