CREATE TABLE job_data (
job_id text NOT NULL,
key text NOT NULL,
data bytea NOT NULL,
PRIMARY KEY (job_id,key),
CONSTRAINT jd_job_id FOREIGN KEY (job_id) REFERENCES jobs
ON DELETE CASCADE
ON UPDATE CASCADE
);

GRANT SELECT,UPDATE,INSERT,DELETE ON job_data TO apache,bigsdb;
