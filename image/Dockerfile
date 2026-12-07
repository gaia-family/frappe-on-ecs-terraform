# syntax=docker/dockerfile:1
#
# Frappe v15 plus the apps listed in apps.json (none by default), and ddtrace
# for Datadog APM.
# Follows frappe_docker's images/layered/Containerfile: build on frappe/build,
# run on frappe/base (both already carry the right Python, Node and nginx).

ARG FRAPPE_IMAGE_BRANCH=version-15

FROM frappe/build:${FRAPPE_IMAGE_BRANCH} AS builder

ARG FRAPPE_REF=v15.128.0
ARG DDTRACE_VERSION=4.17.2

USER frappe

# Extra apps, e.g. ERPNext. See README, "Extra apps".
COPY apps.json /opt/frappe/apps.json

RUN bench init \
      --frappe-branch=${FRAPPE_REF} \
      --apps_path=/opt/frappe/apps.json \
      --no-procfile \
      --no-backups \
      --skip-redis-config-generation \
      --verbose \
      /home/frappe/frappe-bench \
  && cd /home/frappe/frappe-bench \
  && env/bin/pip install --no-cache-dir "ddtrace==${DDTRACE_VERSION}" \
  && echo "{}" > sites/common_site_config.json \
  && find apps -mindepth 1 -path "*/.git" | xargs rm -fr

FROM frappe/base:${FRAPPE_IMAGE_BRANCH}

USER frappe

COPY --from=builder --chown=frappe:0 /home/frappe/frappe-bench /home/frappe/frappe-bench

WORKDIR /home/frappe/frappe-bench

# At runtime sites/ is an EFS mount shared by every task, so built assets
# can't live there. Keep them in the image and let migrate.sh symlink
# sites/assets to this directory on each deploy.
# The same goes for apps.txt, which lists the apps in install order.
RUN mv sites/assets assets && cp sites/apps.txt apps.txt

COPY --chown=frappe:0 --chmod=755 migrate.sh /usr/local/bin/migrate.sh

# The task definition sets each container's command; this is only a default.
CMD ["/home/frappe/frappe-bench/env/bin/gunicorn", "--chdir=/home/frappe/frappe-bench/sites", "--bind=0.0.0.0:8000", "frappe.app:application"]
