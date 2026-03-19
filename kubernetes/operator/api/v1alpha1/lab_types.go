package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// LabSpec defines the desired state of a Lab.
type LabSpec struct {
	Timeout       int32              `json:"timeout,omitempty"`
	Resources     LabResources       `json:"resources,omitempty"`
	Containers    []LabContainer     `json:"containers"`
	Secrets       []LabSecret        `json:"secrets,omitempty"`
	NetworkPolicy LabNetworkPolicy   `json:"networkPolicy,omitempty"`
	MultiVM       bool               `json:"multiVM,omitempty"`
	VMGroups      []VMGroup          `json:"vmGroups,omitempty"`
}

type LabResources struct {
	CPU    string `json:"cpu,omitempty"`
	Memory string `json:"memory,omitempty"`
	Disk   string `json:"disk,omitempty"`
}

type LabContainer struct {
	Name         string            `json:"name"`
	Image        string            `json:"image"`
	Command      []string          `json:"command,omitempty"`
	Args         []string          `json:"args,omitempty"`
	Ports        []LabPort         `json:"ports,omitempty"`
	Env          []LabEnvVar       `json:"env,omitempty"`
	EnvFrom      []LabEnvFrom      `json:"envFrom,omitempty"`
	VolumeMounts []LabVolumeMount  `json:"volumeMounts,omitempty"`
}

type LabPort struct {
	Name     string `json:"name"`
	Port     int32  `json:"port"`
	Protocol string `json:"protocol,omitempty"`
	Public   bool   `json:"public,omitempty"`
}

type LabEnvVar struct {
	Name  string `json:"name"`
	Value string `json:"value"`
}

type LabEnvFrom struct {
	SecretRef    *LabRefName `json:"secretRef,omitempty"`
	ConfigMapRef *LabRefName `json:"configMapRef,omitempty"`
}

type LabRefName struct {
	Name string `json:"name"`
}

type LabVolumeMount struct {
	Name      string `json:"name"`
	MountPath string `json:"mountPath"`
	ReadOnly  bool   `json:"readOnly,omitempty"`
}

type LabSecret struct {
	Name string            `json:"name"`
	Data map[string]string `json:"data,omitempty"`
}

type LabNetworkPolicy struct {
	AllowOutbound bool             `json:"allowOutbound,omitempty"`
	AllowedPorts  []AllowedPort    `json:"allowedPorts,omitempty"`
}

type AllowedPort struct {
	Port     int32  `json:"port"`
	Protocol string `json:"protocol,omitempty"`
}

type VMGroup struct {
	Name       string       `json:"name"`
	Containers []string     `json:"containers"`
	Resources  LabResources `json:"resources,omitempty"`
}

// LabStatus defines the observed state of a Lab.
type LabStatus struct {
	Phase      string       `json:"phase,omitempty"`
	URLs       []LabURL     `json:"urls,omitempty"`
	StartTime  string       `json:"startTime,omitempty"`
	ExpiresAt  string       `json:"expiresAt,omitempty"`
	Node       string       `json:"node,omitempty"`
	Conditions []Condition  `json:"conditions,omitempty"`
}

type LabURL struct {
	Service string `json:"service"`
	URL     string `json:"url"`
}

type Condition struct {
	Type               string `json:"type"`
	Status             string `json:"status"`
	LastTransitionTime string `json:"lastTransitionTime,omitempty"`
	Reason             string `json:"reason,omitempty"`
	Message            string `json:"message,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`
// +kubebuilder:printcolumn:name="Node",type=string,JSONPath=`.status.node`
// +kubebuilder:printcolumn:name="Expires",type=string,JSONPath=`.status.expiresAt`
// +kubebuilder:printcolumn:name="Age",type=date,JSONPath=`.metadata.creationTimestamp`

// Lab is the Schema for the labs API.
type Lab struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   LabSpec   `json:"spec,omitempty"`
	Status LabStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// LabList contains a list of Lab.
type LabList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []Lab `json:"items"`
}

// Default values.
const (
	DefaultTimeout = 3600
	DefaultCPU     = "2"
	DefaultMemory  = "4Gi"
	DefaultDisk    = "20Gi"
)

func (s *LabSpec) GetTimeout() int32 {
	if s.Timeout == 0 {
		return DefaultTimeout
	}
	return s.Timeout
}

func (s *LabSpec) GetCPU() string {
	if s.Resources.CPU == "" {
		return DefaultCPU
	}
	return s.Resources.CPU
}

func (s *LabSpec) GetMemory() string {
	if s.Resources.Memory == "" {
		return DefaultMemory
	}
	return s.Resources.Memory
}
