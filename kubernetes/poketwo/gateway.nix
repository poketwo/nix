{ ... }:

{
  namespaces.poketwo.resources = {
    v1.Service.gateway.spec = {
      selector.app = "gateway";
      ports = [{ port = 80; targetPort = "bridge"; }];
    };

    # A Deployment, not a StatefulSet: its replacement pod is created while the old one is
    # still terminating, and the old gateway keeps its shards until the new one has started
    # (HANDOFF_TIMEOUT_SECS). A StatefulSet only creates the new pod once the old one is gone,
    # so its image pull lands between the close and the resume, and Discord only resumes a
    # session for a few seconds.
    "apps/v1".Deployment.gateway.spec = {
      replicas = 1;
      selector.matchLabels.app = "gateway";
      # On a rollout, terminate the old pod and create the new one together; waiting for the
      # new pod to be Ready first would never end, since it only connects after the handoff.
      strategy.rollingUpdate = { maxSurge = 1; maxUnavailable = 1; };
      template = {
        metadata.labels.app = "gateway";
        spec = {
          containers.gateway = {
            image = "ghcr.io/poketwo/poketwo-rs:production";
            imagePullPolicy = "Always";
            ports = [
              { name = "metrics"; containerPort = 9000; }
              { name = "bridge"; containerPort = 7878; }
            ];
            livenessProbe = {
              httpGet = { path = "/livez"; port = "metrics"; };
              periodSeconds = 30;
              timeoutSeconds = 5;
              # A liveness restart is in place, so no successor comes to take the shards over:
              # do not sit out the handoff timeout.
              terminationGracePeriodSeconds = 30;
            };
            readinessProbe = {
              httpGet = { path = "/readyz"; port = "metrics"; };
              periodSeconds = 2;
              # A shard that resumes counts as down for ~1.2s, and with 1600 shards one is
              # resuming ~23% of the time and three failed probes in a row happen every few minutes.
              failureThreshold = 15;
            };
            resources = {
              requests = { memory = "4Gi"; cpu = "500m"; };
              limits = { memory = "32Gi"; cpu = "8000m"; };
            };
            env = {
              BOT_TOKEN.valueFrom.secretKeyRef = { name = "poketwo"; key = "BOT_TOKEN"; };
              REDIS_PASSWORD.valueFrom.secretKeyRef = { name = "gateway-cache"; key = "redis-password"; };
              REDIS_URL.value = "redis://:$(REDIS_PASSWORD)@valkey-haproxy";
              SHARDS_TOTAL.value = "1600";
              SHARDS_PER_REPLICA.value = "1600";
              WORKERS.value = "1";
              # How long a terminated gateway waits for its successor to be scheduled, pull
              # its image and start. Keep terminationGracePeriodSeconds above it.
              HANDOFF_TIMEOUT_SECS.value = "600";
              METRICS_ADDR.value = "[::]:9000";
              BRIDGE_ADDR.value = "[::]:7878";
              BRIDGE_REPLAY_CONCURRENCY.value = "32";
              ACTIVITY.value = "@Pokétwo help";
              LOG_FORMAT.value = "json";
              RUST_LOG.value = "info";
            };
          };
          imagePullSecrets.ghcr-auth = { };
          terminationGracePeriodSeconds = 660;
        };
      };
    };
  };
}
