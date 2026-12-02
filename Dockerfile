# Dropsight server for Linux: the show without the Mac window, driven from a browser on port 8765.
#   docker build -t dropsight .
#   docker run --network host -v dropsight:/root/.config dropsight
# The sound: see README ("Linux server").
FROM swift:6.4 AS build
WORKDIR /src
COPY . .
RUN swift build -c release --product Dropsight --static-swift-stdlib \
 && cp "$(swift build -c release --show-bin-path)/Dropsight" /dropsight

FROM ubuntu:26.04
RUN apt-get update \
 && apt-get install -y --no-install-recommends pulseaudio-utils alsa-utils ffmpeg libcurl4t64 libxml2-16 ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /dropsight /usr/local/bin/dropsight
COPY Web /usr/local/share/dropsight/Web
EXPOSE 8765
ENTRYPOINT ["dropsight"]
