FROM postgres:16.16-trixie@sha256:ce81150802644ddfac1db4da9e63be6f2a3818aa6ee98a7a28838aeea65dc37a

# I.2
RUN apt-get update \
 && apt-get install -y --no-install-recommends 'postgresql-16-pgtap=1.3.4-*' \
 && rm -rf /var/lib/apt/lists/* \
 && install -d -o postgres -g postgres -m 0700 /var/log/sync
