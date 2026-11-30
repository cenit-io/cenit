FROM ruby:3.2.11-slim-bookworm

WORKDIR /runner
COPY run.rb algorithms.rb /runner/
USER 65534:65534

ENTRYPOINT ["/usr/bin/timeout", "--signal=KILL", "5s", "/usr/local/bin/ruby", "/runner/run.rb"]
