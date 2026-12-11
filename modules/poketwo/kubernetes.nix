{ lib, config, pkgs, inputs, ... }:

let
  cfg = config.poketwo.kubernetes;
  yaml = pkgs.formats.yaml { };

  separator = pkgs.writeText "separator.yaml" "\n---\n";

  initConfiguration = yaml.generate "kubeadm-init.yaml" {
    apiVersion = "kubeadm.k8s.io/v1beta4";
    kind = "InitConfiguration";
    localAPIEndpoint = {
      advertiseAddress = "::";
      bindPort = 443;
    };
    skipPhases = [ "addon/kube-proxy" "addon/coredns" ];
  };

  clusterConfiguration = yaml.generate "kubeadm-cluster.yaml" {
    apiVersion = "kubeadm.k8s.io/v1beta4";
    kind = "ClusterConfiguration";
    kubernetesVersion = "v1.34.3";
    clusterName = "hfym-ds";
    controlPlaneEndpoint = "ds.hfym.co";
    networking.serviceSubnet = "2606:c2c0:5:1:2::/112";
    controllerManager.extraArgs = [{ name = "node-cidr-mask-size-ipv6"; value = "112"; }];
  };

  # `kubeadm upgrade apply/node` ignore InitConfiguration.skipPhases and
  # reinstall the addons: kube-proxy (replaced by Cilium) and CoreDNS (managed
  # in kubernetes/core/coredns.nix). Run upgrades with
  # `--config /etc/kubernetes/kubeadm-upgrade.yaml`.
  upgradeConfiguration = yaml.generate "kubeadm-upgrade.yaml" {
    apiVersion = "kubeadm.k8s.io/v1beta4";
    kind = "UpgradeConfiguration";
    apply.skipPhases = [ "addon/kube-proxy" "addon/coredns" ];
    node.skipPhases = [ "addon/kube-proxy" "addon/coredns" ];
  };

  kubeletConfiguration = yaml.generate "kubeadm-kubelet.yaml" {
    apiVersion = "kubeadm.k8s.io/v1beta1";
    kind = "KubeletConfiguration";
    serverTLSBootstrap = true;
    maxPods = 4096;
  };

  # Drop-in read by every kubelet at start (unlike kubeletConfiguration, which
  # kubeadm only copies to /var/lib/kubelet/config.yaml at join). Floating tags
  # like :production leave every superseded build in the CRI-O store, and the
  # disk-usage GC alone waits until imagefs hits 85%.
  kubeletImageGC = yaml.generate "kubelet-image-gc.conf" {
    apiVersion = "kubelet.config.k8s.io/v1beta1";
    kind = "KubeletConfiguration";
    imageMaximumGCAge = "168h";
  };

  kubeadmYaml = pkgs.concatText "kubeadm.yaml" [
    initConfiguration
    separator
    clusterConfiguration
    separator
    kubeletConfiguration
  ];
in
{
  options.poketwo.kubernetes = {
    enable = lib.mkEnableOption "Enable Kubernetes configuration";
  };

  config = lib.mkIf cfg.enable {
    # Pin kubernetes and cri-o packages to nixpkgs-k8s to keep k8s at 1.34.3
    # while allowing the rest of the system to track nixos-unstable.
    nixpkgs.overlays = [
      (final: prev:
        let k8sPkgs = import inputs.nixpkgs-k8s { inherit (prev.stdenv.hostPlatform) system; config = { allowUnfree = true; }; };
        in {
          kubernetes = k8sPkgs.kubernetes;
          cri-o = k8sPkgs.cri-o;
        })
    ];

    boot = {
      kernel.sysctl = {
        "fs.inotify.max_user_instances" = 8192;
        "fs.inotify.max_user_watches" = 524288;
      };
      kernelModules = [ "br_netfilter" "ip6_tables" "ip6table_mangle" "ip6table_raw" "ip6table_filter" ];
    };

    environment = {
      systemPackages = with pkgs; [ kubernetes conntrack-tools ethtool iptables socat ];
      etc."kubernetes/kubeadm.yaml".source = kubeadmYaml;
      etc."kubernetes/kubeadm-upgrade.yaml".source = upgradeConfiguration;
      etc."kubernetes/kubelet.conf.d/50-image-gc.conf".source = kubeletImageGC;
    };

    virtualisation.cri-o.enable = true;
    # CRI-O 1.34 enforces short-name resolution: an unqualified image such as
    # tryretool/backend fails with "returns ambiguous list" when more than one
    # search registry is configured (the NixOS default is docker.io + quay.io).
    # Every short name in the cluster is a Docker Hub image.
    virtualisation.containers.registries.search = [ "docker.io" ];
    # CRI-O only re-reads registries.conf on SIGHUP, so make a live switch
    # reload it instead of leaving the old search list in memory.
    systemd.services.crio.reloadTriggers = [ config.environment.etc."containers/registries.conf".source ];

    networking.firewall = {
      allowedTCPPorts = [
        # Kubernetes: https://kubernetes.io/docs/reference/networking/ports-and-protocols/
        443 # Kubernetes API server
        2379 # etcd client requests
        2380 # etcd peer communication
        10250 # Kubelet API
        10259 # kube-scheduler
        10257 # kube-controller-manager

        # Cilium: https://docs.cilium.io/en/v1.15/operations/system_requirements/
        4240 # cluster health checks
        4244 # Hubble server
        4245 # Hubble relay

        # MetalLB: https://metallb.universe.tf/#requirements
        7946
      ];

      allowedUDPPorts = [
        # MetalLB: https://metallb.universe.tf/#requirements
        7946 # L2 mode
      ];

      # NodePort services
      allowedTCPPortRanges = [{ from = 30000; to = 32767; }];

      # hostNetwork exporters, scraped by Alloy from the cluster prefix only:
      # node-exporter 9100, cilium-agent 9962,
      # cilium-operator 9963, hubble 9964, metallb frr 7473,
      # blackbox-exporter 9115 (workers, see network.nix).
      extraInputRules = ''
        ip6 saddr 2606:c2c0:5::/48 tcp dport { 9100, 9115, 9962, 9963, 9964, 7473 } accept
      '';
    };

    systemd.services.kubelet = {
      # Provided by basic kubelet.service
      # https://github.com/kubernetes/release/blob/cd53840/cmd/krel/templates/latest/kubelet/kubelet.service

      description = "kubelet: The Kubernetes Node Agent";
      documentation = [ "https://kubernetes.io/docs/" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];

      # For some reason kubelet can't find mount and other basic utilities
      path = [ pkgs.util-linux ];

      serviceConfig = {
        Restart = "always";
        StartLimitIntervalSec = 0;
        RestartSec = 10;

        # Provided by kubeadm drop-in file
        # https://github.com/kubernetes/release/blob/cd53840/cmd/krel/templates/latest/kubeadm/10-kubeadm.conf
        EnvironmentFile = "-/var/lib/kubelet/kubeadm-flags.env";
        ExecStart = ''
          ${pkgs.kubernetes}/bin/kubelet \
            --bootstrap-kubeconfig=/etc/kubernetes/bootstrap-kubelet.conf \
            --kubeconfig=/etc/kubernetes/kubelet.conf \
            --config=/var/lib/kubelet/config.yaml \
            --config-dir=/etc/kubernetes/kubelet.conf.d \
            --node-ip=:: \
            $KUBELET_KUBEADM_ARGS
        '';
      };

      wantedBy = [ "multi-user.target" ];
    };

    # Kubernetes is incompatible with swap
    swapDevices = lib.mkForce [ ];

    # NixOS cri-o config does weird stuff... reverting these
    environment.etc."cni/net.d/10-crio-bridge.conflist".enable = false;
    environment.etc."cni/net.d/99-loopback.conflist".enable = false;
    virtualisation.cri-o.settings.crio.network = lib.mkForce { };
  };
}
