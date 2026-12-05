{ transpire, ... }:

{
  namespaces.external-dns = {
    helmReleases.external-dns = {
      chart = transpire.fetchFromHelm {
        repo = "https://kubernetes-sigs.github.io/external-dns/";
        name = "external-dns";
        version = "1.14.4";
        sha256 = "Fn16uvOUGuzGwEu29ngy2uM09ttKCfNVdqRnEpiOi/g=";
      };
      values = {
        provider.name = "cloudflare";
        env = [{
          name = "CF_API_TOKEN";
          valueFrom.secretKeyRef = { name = "cloudflare-api-token"; key = "token"; };
        }];
        extraArgs = [
          "--domain-filter=hfym.co"
          "--domain-filter=poketwo.io"
          "--domain-filter=poketwo.net"
          "--domain-filter=berkeley.mt"
          "--domain-filter=contestdojo.com"
          "--domain-filter=sfbanorcalarml.org"
          "--domain-filter=lemniscate.education"
          "--domain-filter=tora.dev"
          "--domain-filter=intercollegiatemathtournament.org"
          "--domain-filter=ic.mt"
          "--domain-filter=atomicgrader.com"
          "--cloudflare-proxied"
        ];
        # upsert-only: external-dns creates and updates records but never
        # deletes them, so a source that briefly loses its address (an Ingress
        # whose controller is restarting) cannot take a zone down. Records of
        # removed Ingresses/Services have to be deleted in Cloudflare by hand.
        policy = "upsert-only";
      };
    };

    resources.v1.Secret.cloudflare-api-token = {
      type = "Opaque";
      stringData.token = "";
    };
  };
}
