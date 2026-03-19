package controller

import (
	"encoding/json"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

var ingressRouteGVK = schema.GroupVersionKind{
	Group:   "traefik.io",
	Version: "v1alpha1",
	Kind:    "IngressRoute",
}

// IngressRoute is a simplified Traefik IngressRoute type for creating routes.
type IngressRoute struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`
	Spec              IngressRouteSpec `json:"spec"`
}

type IngressRouteSpec struct {
	EntryPoints []string   `json:"entryPoints,omitempty"`
	Routes      []Route    `json:"routes"`
	TLS         *TLSConfig `json:"tls,omitempty"`
}

type Route struct {
	Match    string         `json:"match"`
	Kind     string         `json:"kind"`
	Services []RouteService `json:"services"`
}

type RouteService struct {
	Name string `json:"name"`
	Port int32  `json:"port"`
}

type TLSConfig struct {
	CertResolver string `json:"certResolver,omitempty"`
}

func toUnstructured(obj interface{}) (*unstructured.Unstructured, error) {
	data, err := json.Marshal(obj)
	if err != nil {
		return nil, err
	}
	var m map[string]interface{}
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, err
	}
	return &unstructured.Unstructured{Object: m}, nil
}
