{ transpire, ... }:

{
  namespaces.poketwo = {
    # Shared Valkey for the gateway and the bot: 3 pods with Sentinel and HAProxy in
    # front, so a drain fails over to a replica instead of emptying it. No persistence.
    helmReleases.valkey = {
      chart = transpire.fetchFromHelm {
        repo = "https://dandydeveloper.github.io/charts";
        name = "redis-ha";
        version = "4.39.0";
        sha256 = "RXbF+K3iQRizyUsVQDpn/iXdNX7inaJ7N3N4OuY5owM=";
      };

      values = {
        fullnameOverride = "valkey";
        image = {
          repository = "docker.io/valkey/valkey";
          tag = "9.1.2";
        };
        auth = true;
        existingSecret = "gateway-cache";
        authKey = "redis-password";
        redis = {
          config = {
            save = ''""'';
            maxmemory-policy = "noeviction";
            min-replicas-to-write = 0;
            # the 10mb default is ~3 s of writes; past that a replica reconnect is a full 46 GB sync
            repl-backlog-size = "1gb";
            client-output-buffer-limit = "replica 16gb 16gb 0";
            # one main thread pinned at 100% stalled the gateway's writes during a 1600-shard
            # re-identify; io threads take socket reads/writes off it
            io-threads = 4;
          };
          # without a cpu request kubernetes copies the limit, reserving 6 cores per pod
          resources = {
            requests = { memory = "64Gi"; cpu = "2000m"; };
            limits = { memory = "128Gi"; cpu = "6000m"; };
          };
          # A fresh replica has no data (no persistence) and full-syncs ~60 GB from the
          # primary, which takes minutes; the default 5 x 15 s budget kills it mid-sync
          # forever, and every attempt forks a full RDB save on the primary.
          startupProbe.failureThreshold = 120;
        };
        persistentVolume.enabled = false;
        podDisruptionBudget.maxUnavailable = 1;
        haproxy = {
          enabled = true;
          # the default of 1 failed check would cut the gateway off on a fork stall
          checkFall = 3;
        };
      };
    };

    resources.v1.Secret.gateway-cache.stringData = {
      redis-password = "";
    };
  };
}
