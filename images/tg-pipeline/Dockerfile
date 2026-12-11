# Platform image for every pipeline job: the pinned terragrunt toolchain plus a locked-down Claude Code.
# Built and pushed by .github/workflows/image.yml; consumers never build or choose it.
# AWS CLI from AWS's own image at a pinned tag: no hand-imported signing key needed.
ARG AWSCLI_VERSION=2.36.25
FROM public.ecr.aws/aws-cli/aws-cli:${AWSCLI_VERSION} AS awscli

FROM public.ecr.aws/docker/library/python:3.12-slim-bookworm

ARG TERRAFORM_VERSION=1.15.8
ARG TERRAGRUNT_VERSION=1.1.2
ARG SOPS_VERSION=3.13.3
ARG OPA_VERSION=1.4.2
ARG GITLEAKS_VERSION=8.30.1
ARG TRUFFLEHOG_VERSION=3.100.1
ARG CHECKOV_VERSION=3.4.14
ARG CLAUDE_CODE_VERSION=2.1.332
ARG NODE_MAJOR=22
ARG TARGETARCH=amd64

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git jq unzip openssh-client \
 && rm -rf /var/lib/apt/lists/*

# Each download is checked against the checksum file its project publishes.
RUN set -x; cd /tmp \
 && curl -fsSLO "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip" \
 && curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_SHA256SUMS" | grep " terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip$" | sha256sum -c - \
 && unzip -q "terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip" terraform -d /usr/local/bin \
 && curl -fsSLO "https://github.com/gruntwork-io/terragrunt/releases/download/v${TERRAGRUNT_VERSION}/terragrunt_linux_${TARGETARCH}" \
 && curl -fsSL "https://github.com/gruntwork-io/terragrunt/releases/download/v${TERRAGRUNT_VERSION}/SHA256SUMS" | grep " terragrunt_linux_${TARGETARCH}$" | sha256sum -c - \
 && install -m 0755 "terragrunt_linux_${TARGETARCH}" /usr/local/bin/terragrunt \
 && curl -fsSLO "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.linux.${TARGETARCH}" \
 && curl -fsSL "https://github.com/getsops/sops/releases/download/v${SOPS_VERSION}/sops-v${SOPS_VERSION}.checksums.txt" | grep " sops-v${SOPS_VERSION}.linux.${TARGETARCH}$" | sha256sum -c - \
 && install -m 0755 "sops-v${SOPS_VERSION}.linux.${TARGETARCH}" /usr/local/bin/sops \
 && curl -fsSLO "https://github.com/open-policy-agent/opa/releases/download/v${OPA_VERSION}/opa_linux_${TARGETARCH}_static" \
 && echo "$(curl -fsSL "https://github.com/open-policy-agent/opa/releases/download/v${OPA_VERSION}/opa_linux_${TARGETARCH}_static.sha256" | awk '{print $1}')  opa_linux_${TARGETARCH}_static" | sha256sum -c - \
 && install -m 0755 "opa_linux_${TARGETARCH}_static" /usr/local/bin/opa \
 && GL_ARCH="$([ "${TARGETARCH}" = amd64 ] && echo x64 || echo "${TARGETARCH}")" \
 && curl -fsSLO "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_${GL_ARCH}.tar.gz" \
 && curl -fsSL "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_checksums.txt" | grep " gitleaks_${GITLEAKS_VERSION}_linux_${GL_ARCH}.tar.gz$" | sha256sum -c - \
 && tar -xzf "gitleaks_${GITLEAKS_VERSION}_linux_${GL_ARCH}.tar.gz" gitleaks && install -m 0755 gitleaks /usr/local/bin/gitleaks \
 && curl -fsSLO "https://github.com/trufflesecurity/trufflehog/releases/download/v${TRUFFLEHOG_VERSION}/trufflehog_${TRUFFLEHOG_VERSION}_linux_${TARGETARCH}.tar.gz" \
 && curl -fsSL "https://github.com/trufflesecurity/trufflehog/releases/download/v${TRUFFLEHOG_VERSION}/trufflehog_${TRUFFLEHOG_VERSION}_checksums.txt" | grep " trufflehog_${TRUFFLEHOG_VERSION}_linux_${TARGETARCH}.tar.gz$" | sha256sum -c - \
 && tar -xzf "trufflehog_${TRUFFLEHOG_VERSION}_linux_${TARGETARCH}.tar.gz" trufflehog && install -m 0755 trufflehog /usr/local/bin/trufflehog \
 && rm -rf /tmp/*

COPY --from=awscli /usr/local/aws-cli /usr/local/aws-cli
RUN ln -s /usr/local/aws-cli/v2/current/bin/aws /usr/local/bin/aws

# Claude Code, pinned through npm (the documented way to pin in a container), updates fully disabled.
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
 && apt-get install -y --no-install-recommends nodejs \
 && npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
 && npm cache clean --force && rm -rf /var/lib/apt/lists/*

# Managed settings outrank anything in the reviewed repository (.claude/, CLAUDE.md, --settings).
COPY managed-settings.json /etc/claude-code/managed-settings.json

ENV DISABLE_UPDATES=1 \
    DISABLE_AUTOUPDATER=1 \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1 \
    TG_PROVIDER_CACHE=1 \
    TG_DEPENDENCY_FETCH_OUTPUT_FROM_STATE=true \
    TG_NON_INTERACTIVE=true \
    TF_IN_AUTOMATION=1 \
    TF_INPUT=0

RUN pip install --no-cache-dir pyyaml==6.0.2
# checkov in its own venv so its pinned dependencies never touch the pipeline scripts' Python.
RUN python3 -m venv /opt/checkov \
 && /opt/checkov/bin/pip install --no-cache-dir "checkov==${CHECKOV_VERSION}" \
 && ln -s /opt/checkov/bin/checkov /usr/local/bin/checkov \
 && checkov --version

RUN terraform version && terragrunt --version && sops --version && opa version && aws --version \
 && gitleaks version && trufflehog --version \
 && claude --version && python3 -c 'import yaml'
