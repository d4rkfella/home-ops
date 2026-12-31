FROM ubuntu:resolute-20261123@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

WORKDIR /tmp
SHELL ["/bin/bash", "-c"]

ENV DEBIAN_FRONTEND="noninteractive" \
    LANG="C.UTF-8" \
    EDITOR=/usr/bin/nano

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        curl ca-certificates gnupg xz-utils unzip python3 shellcheck \
        jq nano bash bash-completion git direnv tigervnc-viewer \
        xdg-utils gum && \
    rm -rf /var/lib/apt/lists/*

COPY --from=ghcr.io/siderolabs/talosctl:v1.15.0@sha256:b11cfd5c80686481e074072dfa07c4588336285be0de42dde7e67f047f857533 /talosctl /usr/local/bin/
RUN talosctl version --client

COPY --from=ghcr.io/fluxcd/flux-cli:v2.10.2@sha256:93ea80c999baa0638323fda24a74780ec74ae28c2866f8a1c8dfb39d0466122f /usr/local/bin/flux /usr/local/bin/
RUN flux --version

COPY --from=ghcr.io/casey/just:1.60.0@sha256:050d4dbf4a7a33a07abe2abc217adb569d74f940590c9291fe11de50dd0a030e /just /usr/local/bin/
RUN just --version

COPY --from=ghcr.io/postfinance/topf:v0.7.0@sha256:3aa1cee1d4ab86f648d6e9ecd4497d83d746e116d0ca9757488ead3993617502 /usr/local/bin/topf /usr/local/bin/
RUN topf --version

COPY --from=ghcr.io/openbao/openbao:2.7.4@sha256:6e7c059d654591ae0bc342e9d86d7f8e8c63ecc3353d1b7ea9087da302969908 /usr/bin/bao /usr/local/bin/
RUN bao --version

COPY --from=ghcr.io/sigstore/cosign/cosign:v3.1.7@sha256:14c59b6bf8c81a92558aef3628978860e0ca4997797cff8d1bb363d61266134d /ko-app/cosign /usr/local/bin/
RUN cosign version

COPY --from=ghcr.io/helmfile/helmfile:v1.10.0@sha256:46f772619eeadf4a587be88b3e767a5ef1857da103695921482bbf2bc89fca94 /usr/local/bin/helmfile /usr/local/bin/
RUN helmfile --version

COPY --from=ghcr.io/astral-sh/uv:0.14.0-trixie@sha256:332faf2b03b9a6792bad9acdff489884ea2f02b83088b02789461e5e69878987 /usr/local/bin/uv* /usr/local/bin/
RUN uv self version && uvx --version

COPY --from=ghcr.io/getsops/sops:v3.13.3@sha256:857f5a151ac0b2bfc55c1e4e5581d66fb8e268e4d106b38e74191f3bac9d58ea /usr/local/bin/sops /usr/local/bin/
RUN sops --version

COPY --from=mikefarah/yq:4.55.1@sha256:fa87b3ad7c976c0bed64906caf15d7038da29b47d70259a613aa7694de6dc71b /usr/bin/yq /usr/local/bin/
RUN yq --version

COPY --from=quay.io/backube/volsync:0.17.0 /usr/local/bin/restic /usr/local/bin/restic
RUN restic version

# renovate: datasource=github-releases depName=kubevirt/kubevirt
ARG VIRTCTL_VERSION=v1.10.0
RUN curl -fsSL -o /usr/local/bin/virtctl https://github.com/kubevirt/kubevirt/releases/download/$VIRTCTL_VERSION/virtctl-$VIRTCTL_VERSION-linux-amd64 && chmod +x /usr/local/bin/virtctl

# renovate: datasource=github-releases depName=helm/helm
ARG HELM_VERSION=v4.3.3
RUN curl -fsSLO "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz{,.sha256}" && \
    sha256sum -c <(echo "$(cat helm-${HELM_VERSION}-linux-amd64.tar.gz.sha256)  helm-${HELM_VERSION}-linux-amd64.tar.gz") && \
    tar -xzf helm-${HELM_VERSION}-linux-amd64.tar.gz --strip-components=1 && \
    mv helm /usr/local/bin/ && \
    rm -rf /tmp/*

# renovate: datasource=docker depName=ghcr.io/siderolabs/kubelet
ARG KUBECTL_VERSION=v1.38.0
RUN curl -fsSLO "https://dl.k8s.io/$KUBECTL_VERSION/bin/linux/amd64/kubectl{,.sig,.cert}" && \
    cosign verify-blob kubectl \
      --certificate kubectl.cert \
      --signature kubectl.sig \
      --certificate-identity krel-staging@k8s-releng-prod.iam.gserviceaccount.com \
      --certificate-oidc-issuer https://accounts.google.com && \
    chmod +x kubectl && mv kubectl /usr/local/bin/ && \
    rm -rf /tmp/*

# renovate: datasource=github-releases depName=evilmartians/lefthook
ARG LEFTHOOK_VERSION=v2.3.3
RUN curl -fsSLO "https://github.com/evilmartians/lefthook/releases/download/${LEFTHOOK_VERSION}/lefthook_${LEFTHOOK_VERSION#v}_amd64.deb" && \
    dpkg -i lefthook_${LEFTHOOK_VERSION#v}_amd64.deb && \
    rm lefthook_${LEFTHOOK_VERSION#v}_amd64.deb

# renovate: datasource=github-releases depName=google/yamlfmt
ARG YAMLFMT_VERSION=v0.21.0
RUN curl -fsSLO "https://github.com/google/yamlfmt/releases/download/${YAMLFMT_VERSION}/yamlfmt_${YAMLFMT_VERSION#v}_Linux_x86_64.tar.gz" && \
    tar -xzf yamlfmt_*.tar.gz yamlfmt && \
    mv yamlfmt /usr/local/bin/ && \
    rm -rf /tmp/*

RUN echo 'source /usr/share/bash-completion/bash_completion' >> ~/.bashrc && \
    echo 'source <(kubectl completion bash)' >> ~/.bashrc && \
    echo 'alias k=kubectl' >> ~/.bashrc && \
    echo 'complete -o default -F __start_kubectl k' >> ~/.bashrc && \
    echo 'eval "$(direnv hook bash)"' >> ~/.bashrc && \
    helm plugin install --verify=false https://github.com/databus23/helm-diff


RUN uv python update-shell && \
    uv cache clean
