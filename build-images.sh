#!/bin/bash

#
# Copyright (C) 2025 Nethesis S.r.l.
# SPDX-License-Identifier: GPL-3.0-or-later
#

# Terminate on error
set -e

# Prepare variables for later use
images=()
# The image will be pushed to GitHub container registry
repobase="${REPOBASE:-ghcr.io/nethserver}"
# Configure the image name
reponame="matrix"
postgres_image="docker.io/postgres:18.7-alpine"
synapse_image="ghcr.io/element-hq/synapse:v1.165.0"
element_image="ghcr.io/element-hq/element-web:v1.12.35"
cinny_image="ghcr.io/cinnyapp/cinny:v4.12.8"
m2a_image="ghcr.io/nethesis/matrix2acrobits:0.0.4"
livekit_image="docker.io/livekit/livekit-server:v1.14.0"
lk_jwt_image="ghcr.io/element-hq/lk-jwt-service:0.10.0"

# Create a new empty container image
container=$(buildah from scratch)

# Node.js 25+ no longer ships Corepack, install it from npm
# renovate: datasource=npm packageName=corepack
corepack_version=0.37.0

# Reuse existing nodebuilder-matrix container, to speed up builds
if ! buildah containers --format "{{.ContainerName}}" | grep -q nodebuilder-matrix; then
    echo "Pulling NodeJS runtime..."
    buildah from --name nodebuilder-matrix -v "${PWD}:/usr/src:Z" docker.io/library/node:26.15.0-slim
    buildah run nodebuilder-matrix sh -c "npm install -g corepack@${corepack_version} && corepack enable"
fi

echo "Build static UI files with node..."
buildah run \
    --workingdir=/usr/src/ui \
    --env="NODE_OPTIONS=--openssl-legacy-provider" \
    --env="VUE_APP_SYNAPSE_VERSION=${synapse_image##*:v}" \
    --env="VUE_APP_ELEMENT_VERSION=${element_image##*:v}" \
    --env="VUE_APP_CINNY_VERSION=${cinny_image##*:v}" \
    nodebuilder-matrix \
    sh -c "yarn install --immutable && yarn build"

# Add imageroot directory to the container image
buildah add "${container}" imageroot /imageroot
buildah add "${container}" ui/dist /ui
# Setup the entrypoint, reserve the TCP ports and the LiveKit TURN relay range, rootless container
buildah config --entrypoint=/ \
    --label="org.nethserver.authorizations=traefik@node:routeadm cluster:accountconsumer node:fwadm,portsadm" \
    --label="org.nethserver.tcp-ports-demand=6" \
    --label="org.nethserver.udp-ports-demand=1024" \
    --label="org.nethserver.rootfull=0" \
    --label="org.nethserver.max-per-node=1" \
    --label="org.nethserver.images=${postgres_image} ${synapse_image} ${element_image} ${cinny_image} ${m2a_image} ${livekit_image} ${lk_jwt_image}" \
    --label="org.nethserver.min-core=3.24.0" \
    "${container}"
# Commit the image
buildah commit "${container}" "${repobase}/${reponame}"

# Append the image URL to the images array
images+=("${repobase}/${reponame}")

#
# NOTICE:
#
# It is possible to build and publish multiple images.
#
# 1. create another buildah container
# 2. add things to it and commit it
# 3. append the image url to the images array
#

#
# Setup CI when pushing to Github. 
# Warning! docker::// protocol expects lowercase letters (,,)
if [[ -n "${CI}" ]]; then
    # Set output value for Github Actions
    printf "images=%s\n" "${images[*],,}" >> "${GITHUB_OUTPUT}"
else
    # Just print info for manual push
    printf "Publish the images with:\n\n"
    for image in "${images[@],,}"; do printf "  buildah push %s docker://%s:%s\n" "${image}" "${image}" "${IMAGETAG:-latest}" ; done
    printf "\n"
fi
