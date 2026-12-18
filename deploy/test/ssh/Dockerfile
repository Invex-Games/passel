# syntax=docker/dockerfile:1
#
# A throwaway SSH server for deploy/test/ssh-deploy.sh: the deploy user, an sshd that accepts only keys, and the real
# deploy gate as the key's forced command, in its test mode with a fake docker. It lets the Deploy and Rollback
# targets' SSH path run end to end without the owner's server. Build it from the repository's root.
FROM alpine:3

RUN apk add --no-cache bash coreutils openssh-server util-linux \
    && adduser -D -s /bin/bash passel-deploy \
    && sed -i "s/^passel-deploy:!/passel-deploy:*/" /etc/shadow \
    && ssh-keygen -A \
    && printf '%s\n' \
        'PasswordAuthentication no' \
        'KbdInteractiveAuthentication no' \
        'PermitRootLogin no' \
        'PermitUserEnvironment no' \
        'AllowUsers passel-deploy' \
        >/etc/ssh/sshd_config.d/passel.conf

COPY --chmod=755 deploy/server/passel-deploy-gate /usr/local/bin/passel-deploy-gate
COPY --chmod=755 deploy/test/fake-docker /usr/local/fakebin/docker

# The gate's test root, with the files it checks for
RUN install -d -o passel-deploy -g passel-deploy /home/passel-deploy/root \
    && install -o passel-deploy -g passel-deploy -m 600 /dev/null /home/passel-deploy/root/compose.yaml \
    && install -o passel-deploy -g passel-deploy -m 600 /dev/null /home/passel-deploy/root/.env

EXPOSE 22
CMD ["/usr/sbin/sshd", "-D", "-e"]
