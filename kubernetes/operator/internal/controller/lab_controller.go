package controller

import (
	"context"
	"fmt"
	"time"

	corev1 "k8s.io/api/core/v1"
	networkingv1 "k8s.io/api/networking/v1"
	"k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/util/intstr"
	"k8s.io/client-go/tools/record"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/log"

	labsv1alpha1 "github.com/ssahani/conf-computing/operator/api/v1alpha1"
)

const (
	labFinalizer = "labs.ephemeral.io/finalizer"
	labNamespace = "labs"
)

// LabReconciler reconciles Lab objects.
type LabReconciler struct {
	client.Client
	Scheme           *runtime.Scheme
	Recorder         record.EventRecorder
	LabDomain        string
	IngressIP        string
	CloudflareToken  string
	CloudflareZoneID string
}

// +kubebuilder:rbac:groups=labs.ephemeral.io,resources=labs,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=labs.ephemeral.io,resources=labs/status,verbs=get;update;patch
// +kubebuilder:rbac:groups=labs.ephemeral.io,resources=labs/finalizers,verbs=update
// +kubebuilder:rbac:groups="",resources=pods;services;secrets;configmaps,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=networking.k8s.io,resources=networkpolicies,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups=traefik.io,resources=ingressroutes;ingressroutetcps,verbs=get;list;watch;create;update;patch;delete
// +kubebuilder:rbac:groups="",resources=events,verbs=create;patch

func (r *LabReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	logger := log.FromContext(ctx)

	var lab labsv1alpha1.Lab
	if err := r.Get(ctx, req.NamespacedName, &lab); err != nil {
		if errors.IsNotFound(err) {
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	// Handle deletion.
	if !lab.DeletionTimestamp.IsZero() {
		return r.handleDeletion(ctx, &lab)
	}

	// Add finalizer if not present.
	if !controllerutil.ContainsFinalizer(&lab, labFinalizer) {
		controllerutil.AddFinalizer(&lab, labFinalizer)
		if err := r.Update(ctx, &lab); err != nil {
			return ctrl.Result{}, err
		}
		return ctrl.Result{Requeue: true}, nil
	}

	// Provision lab if not yet running.
	if lab.Status.Phase == "" || lab.Status.Phase == "Pending" {
		return r.provision(ctx, &lab)
	}

	// Running labs: update node, check expiration.
	if lab.Status.Phase == "Running" {
		// Update node info if not yet set.
		if lab.Status.Node == "" {
			var pod corev1.Pod
			if err := r.Get(ctx, types.NamespacedName{Name: lab.Name, Namespace: labNamespace}, &pod); err == nil && pod.Spec.NodeName != "" {
				lab.Status.Node = pod.Spec.NodeName
				_ = r.Status().Update(ctx, &lab)
			}
		}

		// Check timeout expiration.
		if lab.Status.ExpiresAt != "" {
			expiresAt, err := time.Parse(time.RFC3339, lab.Status.ExpiresAt)
			if err == nil && time.Now().UTC().After(expiresAt) {
				logger.Info("lab expired, deleting", "lab", lab.Name)
				r.Recorder.Event(&lab, corev1.EventTypeNormal, "Expired", "Lab timeout reached, initiating cleanup")
				if err := r.Delete(ctx, &lab); err != nil {
					return ctrl.Result{}, err
				}
				return ctrl.Result{}, nil
			}
		}

		return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
	}

	// Don't requeue failed labs.
	return ctrl.Result{}, nil
}

func (r *LabReconciler) provision(ctx context.Context, lab *labsv1alpha1.Lab) (ctrl.Result, error) {
	logger := log.FromContext(ctx)
	logger.Info("provisioning lab", "lab", lab.Name)

	// Update status to Provisioning.
	lab.Status.Phase = "Provisioning"
	if err := r.Status().Update(ctx, lab); err != nil {
		return ctrl.Result{}, err
	}

	// Create secrets.
	for _, s := range lab.Spec.Secrets {
		if err := r.createSecret(ctx, lab, s); err != nil {
			return r.setFailed(ctx, lab, "SecretCreationFailed", err)
		}
	}

	// Create pod.
	if err := r.createPod(ctx, lab); err != nil {
		return r.setFailed(ctx, lab, "PodCreationFailed", err)
	}

	// Create service for public ports.
	publicPorts := r.collectPublicPorts(lab)
	if len(publicPorts) > 0 {
		if err := r.createService(ctx, lab, publicPorts); err != nil {
			return r.setFailed(ctx, lab, "ServiceCreationFailed", err)
		}
		// Create IngressRoutes.
		if err := r.createIngressRoutes(ctx, lab, publicPorts); err != nil {
			logger.Error(err, "failed to create IngressRoutes (non-fatal)")
		}
	}

	// Create per-lab network policy.
	if err := r.createNetworkPolicy(ctx, lab); err != nil {
		return r.setFailed(ctx, lab, "NetworkPolicyCreationFailed", err)
	}

	// Create DNS records.
	urls := r.createDNSRecords(ctx, lab, publicPorts)

	// Update status to Running.
	now := time.Now().UTC()
	timeout := time.Duration(lab.Spec.GetTimeout()) * time.Second

	lab.Status.Phase = "Running"
	lab.Status.StartTime = now.Format(time.RFC3339)
	lab.Status.ExpiresAt = now.Add(timeout).Format(time.RFC3339)
	lab.Status.URLs = urls

	if err := r.Status().Update(ctx, lab); err != nil {
		return ctrl.Result{}, err
	}

	r.Recorder.Eventf(lab, corev1.EventTypeNormal, "Created",
		"Lab created, expires at %s", lab.Status.ExpiresAt)
	logger.Info("lab provisioned", "lab", lab.Name, "expiresAt", lab.Status.ExpiresAt)

	return ctrl.Result{RequeueAfter: 30 * time.Second}, nil
}

func (r *LabReconciler) handleDeletion(ctx context.Context, lab *labsv1alpha1.Lab) (ctrl.Result, error) {
	logger := log.FromContext(ctx)
	logger.Info("cleaning up lab", "lab", lab.Name)

	lab.Status.Phase = "Destroying"
	_ = r.Status().Update(ctx, lab)

	// Delete DNS records.
	publicPorts := r.collectPublicPorts(lab)
	r.deleteDNSRecords(ctx, lab, publicPorts)

	// Remove finalizer — K8s owner references cascade-delete child resources.
	controllerutil.RemoveFinalizer(lab, labFinalizer)
	if err := r.Update(ctx, lab); err != nil {
		return ctrl.Result{}, err
	}

	logger.Info("lab cleanup complete", "lab", lab.Name)
	return ctrl.Result{}, nil
}

func (r *LabReconciler) createPod(ctx context.Context, lab *labsv1alpha1.Lab) error {
	// Check if already exists.
	existing := &corev1.Pod{}
	err := r.Get(ctx, types.NamespacedName{Name: lab.Name, Namespace: labNamespace}, existing)
	if err == nil {
		return nil // Already exists.
	}
	if !errors.IsNotFound(err) {
		return err
	}

	// Build containers.
	var containers []corev1.Container
	for _, c := range lab.Spec.Containers {
		container := corev1.Container{
			Name:    c.Name,
			Image:   c.Image,
			Command: c.Command,
			Args:    c.Args,
			Resources: corev1.ResourceRequirements{
				Requests: corev1.ResourceList{
					corev1.ResourceCPU:    resource.MustParse(lab.Spec.GetCPU()),
					corev1.ResourceMemory: resource.MustParse(lab.Spec.GetMemory()),
				},
				Limits: corev1.ResourceList{
					corev1.ResourceCPU:    resource.MustParse(lab.Spec.GetCPU()),
					corev1.ResourceMemory: resource.MustParse(lab.Spec.GetMemory()),
				},
			},
			SecurityContext: &corev1.SecurityContext{
				AllowPrivilegeEscalation: ptrBool(false),
				Capabilities: &corev1.Capabilities{
					Drop: []corev1.Capability{"ALL"},
				},
			},
		}

		// Ports.
		for _, p := range c.Ports {
			proto := corev1.ProtocolTCP
			if p.Protocol == "UDP" {
				proto = corev1.ProtocolUDP
			}
			container.Ports = append(container.Ports, corev1.ContainerPort{
				Name:          p.Name,
				ContainerPort: p.Port,
				Protocol:      proto,
			})
		}

		// Environment variables.
		container.Env = append(container.Env,
			corev1.EnvVar{Name: "LAB_ID", Value: lab.Name},
			corev1.EnvVar{Name: "LAB_DOMAIN", Value: r.LabDomain},
		)
		for _, e := range c.Env {
			container.Env = append(container.Env, corev1.EnvVar{Name: e.Name, Value: e.Value})
		}

		// EnvFrom.
		for _, ef := range c.EnvFrom {
			if ef.SecretRef != nil {
				container.EnvFrom = append(container.EnvFrom, corev1.EnvFromSource{
					SecretRef: &corev1.SecretEnvSource{
						LocalObjectReference: corev1.LocalObjectReference{Name: ef.SecretRef.Name},
					},
				})
			}
			if ef.ConfigMapRef != nil {
				container.EnvFrom = append(container.EnvFrom, corev1.EnvFromSource{
					ConfigMapRef: &corev1.ConfigMapEnvSource{
						LocalObjectReference: corev1.LocalObjectReference{Name: ef.ConfigMapRef.Name},
					},
				})
			}
		}

		// Volume mounts.
		for _, vm := range c.VolumeMounts {
			container.VolumeMounts = append(container.VolumeMounts, corev1.VolumeMount{
				Name:      vm.Name,
				MountPath: vm.MountPath,
				ReadOnly:  vm.ReadOnly,
			})
		}

		containers = append(containers, container)
	}

	// Volumes from secrets.
	var volumes []corev1.Volume
	for _, s := range lab.Spec.Secrets {
		volumes = append(volumes, corev1.Volume{
			Name: s.Name,
			VolumeSource: corev1.VolumeSource{
				Secret: &corev1.SecretVolumeSource{
					SecretName: fmt.Sprintf("%s-%s", lab.Name, s.Name),
				},
			},
		})
	}

	runtimeClass := "kata-clh"
	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{
			Name:      lab.Name,
			Namespace: labNamespace,
			Labels: map[string]string{
				"labs.ephemeral.io/lab-id":     lab.Name,
				"labs.ephemeral.io/managed-by": "lab-operator",
			},
			Annotations: map[string]string{
				"labs.ephemeral.io/timeout": fmt.Sprintf("%d", lab.Spec.GetTimeout()),
			},
		},
		Spec: corev1.PodSpec{
			RuntimeClassName:             &runtimeClass,
			Containers:                   containers,
			Volumes:                      volumes,
			RestartPolicy:                corev1.RestartPolicyNever,
			AutomountServiceAccountToken: ptrBool(false),
			EnableServiceLinks:           ptrBool(false),
			DNSPolicy:                    corev1.DNSDefault,
			SecurityContext: &corev1.PodSecurityContext{
				SeccompProfile: &corev1.SeccompProfile{
					Type: corev1.SeccompProfileTypeRuntimeDefault,
				},
			},
			Tolerations: []corev1.Toleration{
				{
					Key:      "ephemeral.io/burst",
					Operator: corev1.TolerationOpEqual,
					Value:    "fargate",
					Effect:   corev1.TaintEffectPreferNoSchedule,
				},
				{
					Key:      "node.kubernetes.io/disk-pressure",
					Operator: corev1.TolerationOpExists,
					Effect:   corev1.TaintEffectNoSchedule,
				},
			},
			Affinity: &corev1.Affinity{
				NodeAffinity: &corev1.NodeAffinity{
					PreferredDuringSchedulingIgnoredDuringExecution: []corev1.PreferredSchedulingTerm{
						{
							Weight: 100,
							Preference: corev1.NodeSelectorTerm{
								MatchExpressions: []corev1.NodeSelectorRequirement{
									{
										Key:      "node.kubernetes.io/type",
										Operator: corev1.NodeSelectorOpNotIn,
										Values:   []string{"fargate"},
									},
								},
							},
						},
					},
				},
			},
		},
	}

	// Set owner reference for cascade deletion.
	if err := ctrl.SetControllerReference(lab, pod, r.Scheme); err != nil {
		return err
	}

	return r.Create(ctx, pod)
}

func (r *LabReconciler) createService(ctx context.Context, lab *labsv1alpha1.Lab, publicPorts []labsv1alpha1.LabPort) error {
	svcName := fmt.Sprintf("%s-svc", lab.Name)

	existing := &corev1.Service{}
	if err := r.Get(ctx, types.NamespacedName{Name: svcName, Namespace: labNamespace}, existing); err == nil {
		return nil
	} else if !errors.IsNotFound(err) {
		return err
	}

	var ports []corev1.ServicePort
	for _, p := range publicPorts {
		proto := corev1.ProtocolTCP
		if p.Protocol == "UDP" {
			proto = corev1.ProtocolUDP
		}
		ports = append(ports, corev1.ServicePort{
			Name:       p.Name,
			Port:       p.Port,
			TargetPort: intstr.FromInt32(p.Port),
			Protocol:   proto,
		})
	}

	svc := &corev1.Service{
		ObjectMeta: metav1.ObjectMeta{
			Name:      svcName,
			Namespace: labNamespace,
			Labels: map[string]string{
				"labs.ephemeral.io/lab-id":     lab.Name,
				"labs.ephemeral.io/managed-by": "lab-operator",
			},
		},
		Spec: corev1.ServiceSpec{
			Selector: map[string]string{
				"labs.ephemeral.io/lab-id": lab.Name,
			},
			Ports: ports,
			Type:  corev1.ServiceTypeClusterIP,
		},
	}

	if err := ctrl.SetControllerReference(lab, svc, r.Scheme); err != nil {
		return err
	}

	return r.Create(ctx, svc)
}

func (r *LabReconciler) createNetworkPolicy(ctx context.Context, lab *labsv1alpha1.Lab) error {
	npName := fmt.Sprintf("%s-netpol", lab.Name)

	existing := &networkingv1.NetworkPolicy{}
	if err := r.Get(ctx, types.NamespacedName{Name: npName, Namespace: labNamespace}, existing); err == nil {
		return nil
	} else if !errors.IsNotFound(err) {
		return err
	}

	// DNS egress.
	dnsPort53UDP := intstr.FromInt32(53)
	dnsPort53TCP := intstr.FromInt32(53)
	protoUDP := corev1.ProtocolUDP
	protoTCP := corev1.ProtocolTCP

	egressRules := []networkingv1.NetworkPolicyEgressRule{
		{
			Ports: []networkingv1.NetworkPolicyPort{
				{Protocol: &protoUDP, Port: &dnsPort53UDP},
				{Protocol: &protoTCP, Port: &dnsPort53TCP},
			},
		},
	}

	// Intra-lab egress.
	egressRules = append(egressRules, networkingv1.NetworkPolicyEgressRule{
		To: []networkingv1.NetworkPolicyPeer{
			{
				PodSelector: &metav1.LabelSelector{
					MatchLabels: map[string]string{
						"labs.ephemeral.io/lab-id": lab.Name,
					},
				},
			},
		},
	})

	// Outbound egress.
	if lab.Spec.NetworkPolicy.AllowOutbound {
		except := []string{"169.254.169.254/32", "10.43.0.0/16"}
		peer := networkingv1.NetworkPolicyPeer{
			IPBlock: &networkingv1.IPBlock{
				CIDR:   "0.0.0.0/0",
				Except: except,
			},
		}
		if len(lab.Spec.NetworkPolicy.AllowedPorts) > 0 {
			var ports []networkingv1.NetworkPolicyPort
			for _, ap := range lab.Spec.NetworkPolicy.AllowedPorts {
				p := intstr.FromInt32(ap.Port)
				proto := corev1.ProtocolTCP
				if ap.Protocol == "UDP" {
					proto = corev1.ProtocolUDP
				}
				ports = append(ports, networkingv1.NetworkPolicyPort{
					Protocol: &proto,
					Port:     &p,
				})
			}
			egressRules = append(egressRules, networkingv1.NetworkPolicyEgressRule{
				To:    []networkingv1.NetworkPolicyPeer{peer},
				Ports: ports,
			})
		} else {
			egressRules = append(egressRules, networkingv1.NetworkPolicyEgressRule{
				To: []networkingv1.NetworkPolicyPeer{peer},
			})
		}
	}

	np := &networkingv1.NetworkPolicy{
		ObjectMeta: metav1.ObjectMeta{
			Name:      npName,
			Namespace: labNamespace,
			Labels: map[string]string{
				"labs.ephemeral.io/lab-id":     lab.Name,
				"labs.ephemeral.io/managed-by": "lab-operator",
			},
		},
		Spec: networkingv1.NetworkPolicySpec{
			PodSelector: metav1.LabelSelector{
				MatchLabels: map[string]string{
					"labs.ephemeral.io/lab-id": lab.Name,
				},
			},
			PolicyTypes: []networkingv1.PolicyType{
				networkingv1.PolicyTypeIngress,
				networkingv1.PolicyTypeEgress,
			},
			Ingress: []networkingv1.NetworkPolicyIngressRule{
				{
					From: []networkingv1.NetworkPolicyPeer{
						{
							NamespaceSelector: &metav1.LabelSelector{
								MatchLabels: map[string]string{"name": "traefik"},
							},
						},
					},
				},
				{
					From: []networkingv1.NetworkPolicyPeer{
						{
							PodSelector: &metav1.LabelSelector{
								MatchLabels: map[string]string{
									"labs.ephemeral.io/lab-id": lab.Name,
								},
							},
						},
					},
				},
			},
			Egress: egressRules,
		},
	}

	if err := ctrl.SetControllerReference(lab, np, r.Scheme); err != nil {
		return err
	}

	return r.Create(ctx, np)
}

func (r *LabReconciler) createSecret(ctx context.Context, lab *labsv1alpha1.Lab, s labsv1alpha1.LabSecret) error {
	secretName := fmt.Sprintf("%s-%s", lab.Name, s.Name)

	existing := &corev1.Secret{}
	if err := r.Get(ctx, types.NamespacedName{Name: secretName, Namespace: labNamespace}, existing); err == nil {
		return nil
	} else if !errors.IsNotFound(err) {
		return err
	}

	secret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{
			Name:      secretName,
			Namespace: labNamespace,
			Labels: map[string]string{
				"labs.ephemeral.io/lab-id": lab.Name,
			},
		},
		StringData: s.Data,
	}

	if err := ctrl.SetControllerReference(lab, secret, r.Scheme); err != nil {
		return err
	}

	return r.Create(ctx, secret)
}

func (r *LabReconciler) createIngressRoutes(ctx context.Context, lab *labsv1alpha1.Lab, publicPorts []labsv1alpha1.LabPort) error {
	svcName := fmt.Sprintf("%s-svc", lab.Name)

	for _, p := range publicPorts {
		routeName := fmt.Sprintf("%s-%s-route", lab.Name, p.Name)
		hostname := fmt.Sprintf("%s-%s.%s", lab.Name, p.Name, r.LabDomain)

		route := &IngressRoute{
			TypeMeta: metav1.TypeMeta{
				APIVersion: "traefik.io/v1alpha1",
				Kind:       "IngressRoute",
			},
			ObjectMeta: metav1.ObjectMeta{
				Name:      routeName,
				Namespace: labNamespace,
				Labels: map[string]string{
					"labs.ephemeral.io/lab-id":     lab.Name,
					"labs.ephemeral.io/managed-by": "lab-operator",
				},
				OwnerReferences: []metav1.OwnerReference{
					{
						APIVersion:         lab.APIVersion,
						Kind:               lab.Kind,
						Name:               lab.Name,
						UID:                lab.UID,
						Controller:         ptrBool(true),
						BlockOwnerDeletion: ptrBool(true),
					},
				},
			},
			Spec: IngressRouteSpec{
				EntryPoints: []string{"websecure"},
				Routes: []Route{
					{
						Match: fmt.Sprintf("Host(`%s`)", hostname),
						Kind:  "Rule",
						Services: []RouteService{
							{Name: svcName, Port: p.Port},
						},
					},
				},
				TLS: &TLSConfig{CertResolver: "letsencrypt"},
			},
		}

		// Use unstructured to create since Traefik CRD types aren't in our scheme.
		u, err := toUnstructured(route)
		if err != nil {
			return err
		}
		u.SetGroupVersionKind(ingressRouteGVK)

		existing := u.DeepCopy()
		err = r.Get(ctx, types.NamespacedName{Name: routeName, Namespace: labNamespace}, existing)
		if err != nil {
			if errors.IsNotFound(err) {
				if err := r.Create(ctx, u); err != nil {
					return err
				}
			} else {
				return err
			}
		}
	}

	return nil
}

func (r *LabReconciler) collectPublicPorts(lab *labsv1alpha1.Lab) []labsv1alpha1.LabPort {
	var ports []labsv1alpha1.LabPort
	for _, c := range lab.Spec.Containers {
		for _, p := range c.Ports {
			if p.Public {
				ports = append(ports, p)
			}
		}
	}
	return ports
}

func (r *LabReconciler) setFailed(ctx context.Context, lab *labsv1alpha1.Lab, reason string, err error) (ctrl.Result, error) {
	logger := log.FromContext(ctx)
	logger.Error(err, "lab provisioning failed", "lab", lab.Name, "reason", reason)

	lab.Status.Phase = "Failed"
	lab.Status.Conditions = append(lab.Status.Conditions, labsv1alpha1.Condition{
		Type:               "Failed",
		Status:             "True",
		LastTransitionTime: time.Now().UTC().Format(time.RFC3339),
		Reason:             reason,
		Message:            err.Error(),
	})
	_ = r.Status().Update(ctx, lab)

	r.Recorder.Eventf(lab, corev1.EventTypeWarning, reason, "Lab provisioning failed: %v", err)
	// Don't requeue failed labs — requires manual intervention or deletion.
	return ctrl.Result{}, nil
}

func (r *LabReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&labsv1alpha1.Lab{}).
		Owns(&corev1.Pod{}).
		Owns(&corev1.Service{}).
		Owns(&networkingv1.NetworkPolicy{}).
		Complete(r)
}

func ptrBool(b bool) *bool { return &b }
