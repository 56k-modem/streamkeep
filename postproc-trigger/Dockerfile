FROM docker:cli
LABEL org.opencontainers.image.source https://github.com/56k-modem/streamkeep
RUN apk add --no-cache bash
COPY watch-postproc.sh /watch-postproc.sh
RUN chmod +x /watch-postproc.sh
ENTRYPOINT ["/bin/bash", "/watch-postproc.sh"]
