package main

import (
	"os"
	"time"

	"github.com/sirupsen/logrus"
)

var deploymentDetailsMap map[string]string
var log *logrus.Logger

func init() {
	initializeLogger()
	loadDeploymentDetails()
}

func initializeLogger() {
	log = logrus.New()
	log.Level = logrus.DebugLevel
	log.Formatter = &logrus.JSONFormatter{
		FieldMap: logrus.FieldMap{
			logrus.FieldKeyTime:  "timestamp",
			logrus.FieldKeyLevel: "severity",
			logrus.FieldKeyMsg:   "message",
		},
		TimestampFormat: time.RFC3339Nano,
	}
	log.Out = os.Stdout
}

func loadDeploymentDetails() {
	deploymentDetailsMap = make(map[string]string)
	hostname, _ := os.Hostname()
	deploymentDetailsMap["HOSTNAME"] = hostname
	deploymentDetailsMap["CLUSTERNAME"] = os.Getenv("EKS_CLUSTER_NAME")
	deploymentDetailsMap["ZONE"] = os.Getenv("NODE_ZONE")
}
