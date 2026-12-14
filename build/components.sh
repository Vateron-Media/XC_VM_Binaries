# All components are built unless the release workflow selects a subset.
COMPONENTS=(nginx nginx_rtmp php network)

builds_component() {
    [[ " ${BUILD_COMPONENTS:-${COMPONENTS[*]}} " == *" $1 "* ]]
}
