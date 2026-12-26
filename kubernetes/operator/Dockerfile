FROM golang:1.27-alpine AS builder

WORKDIR /app

COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /lab-operator .

FROM gcr.io/distroless/static:nonroot

COPY --from=builder /lab-operator /lab-operator

USER 65532:65532

ENTRYPOINT ["/lab-operator"]
